import { Request, Response } from 'express';
import { DgiiEcfService } from '@core/services/DgiiEcf.service';
import { ResponseApi } from '@utils/typescript/responseApi';
import { DgiiReceptionService } from '@core/services/DgiiReception.service';
import { DgiiCommercialApprovalService } from '@core/services/DgiiCommercialApproval.service';
import { DgiiAuthService } from '@core/services/DgiiAuth.service';
import { randomUUID } from 'crypto';

const DIAGNOSTIC_RESPONSE_HEADERS = [
  'content-type', 'content-length', 'server', 'date', 'via',
  'x-request-id', 'x-correlation-id', 'traceparent', 'retry-after',
];

function readHeader(headers: any, name: string): string | undefined {
  const value = headers?.get?.(name) ?? headers?.[name] ?? headers?.[name.toLowerCase()];
  return value === undefined || value === null ? undefined : String(value).slice(0, 240);
}

function getUpstreamDiagnostics(error: any): Record<string, any> {
  const cause = error?.cause || error;
  const upstreamResponse = cause?.response || error?.response;
  const responseReceived = Boolean(upstreamResponse);
  const responseHeaders = upstreamResponse?.headers || {};
  const requestHeaders = cause?.config?.headers || error?.config?.headers || {};
  const body = error?.data ?? upstreamResponse?.data;
  let bodyBytes = 0;
  if (typeof body === 'string') bodyBytes = Buffer.byteLength(body, 'utf8');
  else if (Buffer.isBuffer(body)) bodyBytes = body.length;
  else if (body !== undefined && body !== null) {
    try { bodyBytes = Buffer.byteLength(JSON.stringify(body), 'utf8'); } catch { bodyBytes = -1; }
  }

  const baseURL = error?.baseURL || cause?.config?.baseURL;
  const resource = error?.resource || cause?.config?.url;
  let endpoint: string | undefined;
  try {
    if (resource) {
      const parsed = new URL(String(resource), baseURL || 'https://unknown.invalid');
      endpoint = `${parsed.origin}${parsed.pathname}`;
    }
  } catch { endpoint = String(resource || '').split('?')[0].slice(0, 300) || undefined; }

  const selectedResponseHeaders = Object.fromEntries(
    DIAGNOSTIC_RESPONSE_HEADERS
      .map(name => [name, readHeader(responseHeaders, name)] as const)
      .filter((entry): entry is readonly [string, string] => Boolean(entry[1]))
  );

  return {
    upstream_status: Number(error?.status || upstreamResponse?.status) || null,
    upstream_status_text: String(error?.statusText || upstreamResponse?.statusText || '').slice(0, 160) || null,
    upstream_code: error?.code || cause?.code || null,
    upstream_method: String(error?.method || cause?.config?.method || '').toUpperCase() || null,
    upstream_endpoint: endpoint || null,
    request_content_type: readHeader(requestHeaders, 'content-type') || null,
    request_content_length: readHeader(requestHeaders, 'content-length') || null,
    response_received: responseReceived,
    response_body_bytes: responseReceived ? bodyBytes : null,
    response_body_empty: responseReceived && bodyBytes === 0,
    response_headers: selectedResponseHeaders,
  };
}

export class DgiiController {
  public static handleNovacDgiiRequest = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);
    const requestId = randomUUID();

    try {
      const dgiiEcfService = DgiiEcfService.getInstance();
      const jsonData = req.body;
      const result = await dgiiEcfService.addToQueue(jsonData);
      response.add_status(200).add_msg(result.message).add_data({ ...result.data, request_id: requestId }).send();
    } catch (error) {
      const safeError = error as any;
      const code = safeError?.code || safeError?.cause?.code;
      const timeout = ['ECONNABORTED', 'ETIMEDOUT', 'UND_ERR_CONNECT_TIMEOUT'].includes(code);
      const upstreamStatus = Number(safeError?.httpStatus || safeError?.status || safeError?.response?.status);
      const status = [401, 403, 504].includes(upstreamStatus) ? upstreamStatus : timeout ? 504 : 502;
      console.error('DGII request failed', { request_id: requestId, code: safeError?.code, status });
      response.add_status(status).add_msg(safeError?.message || 'Error procesando la solicitud')
        .add_data({ request_id: requestId, code: safeError?.code || 'DGII_SEND_ERROR', trackId: safeError?.trackId || null, sequenceStatus: safeError?.sequenceStatus || 'unknown', secuenciaUtilizada: safeError?.secuenciaUtilizada === true, retryable: safeError?.retryable === true })
        .send();
    }
  };

  public static handleNovacDgiiPrepare = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);
    const requestId = randomUUID();

    try {
      const service = DgiiEcfService.getInstance();
      const prepared = await service.prepareForRequest(req.body?.document || req.body);
      response.add_status(200).add_msg('e-CF firmado').add_data({ ...prepared, request_id: requestId }).send();
    } catch (error) {
      const safeError = error as any;
      console.error('DGII prepare failed', { request_id: requestId, code: safeError?.code });
      response.add_status(422).add_msg('No fue posible generar y firmar el e-CF')
        .add_data({ request_id: requestId, code: safeError?.code || 'ECF_SIGNING_ERROR' }).send();
    }
  };

  public static handleNovacDgiiTransmit = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);
    const requestId = randomUUID();

    try {
      const service = DgiiEcfService.getInstance();
      const result = await service.transmitForRequest(req.body?.document, req.body?.prepared);
      response.add_status(200).add_msg(result.message).add_data({ ...result.data, request_id: requestId }).send();
    } catch (error) {
      const safeError = error as any;
      const code = safeError?.code || safeError?.cause?.code;
      const timeout = ['ECONNABORTED', 'ETIMEDOUT', 'UND_ERR_CONNECT_TIMEOUT'].includes(code);
      const upstreamStatus = Number(safeError?.httpStatus || safeError?.status || safeError?.response?.status);
      const status = [401, 403, 504].includes(upstreamStatus) ? upstreamStatus : timeout ? 504 : 502;
      const diagnostics = getUpstreamDiagnostics(safeError);
      console.error('DGII transmit failed', { request_id: requestId, code: safeError?.code, status, diagnostics });
      // The SDK can throw the upstream response body directly.
      const errorData = safeError?.response?.data || safeError?.data || safeError || {};
      const trackId = safeError?.trackId || errorData.trackId || null;
      const state = String(errorData.estado || '').trim().toLowerCase();
      const rejected = state === 'rechazado' || state === 'rejected';
      const mensajes = Array.isArray(errorData.mensajes) ? errorData.mensajes : [];
      const sequenceUsed = safeError?.secuenciaUtilizada === true || errorData.secuenciaUtilizada === true ||
        mensajes.some(item => String(item?.codigo) === '75');
      response.add_status(status).add_msg(safeError?.message || 'No fue posible transmitir el e-CF a DGII')
        .add_data({
          request_id: requestId,
          code: safeError?.code || errorData.code || 'DGII_SEND_ERROR',
          trackId,
          transmissionStatus: safeError?.transmissionStatus || errorData.transmissionStatus || 'unknown',
          sequenceStatus: safeError?.sequenceStatus || errorData.sequenceStatus || (sequenceUsed ? 'used' : 'unknown'),
          secuenciaUtilizada: sequenceUsed,
          retryable: safeError?.retryable === true,
          ...(rejected ? { estado: errorData.estado, mensajes } : {}),
          diagnostics,
        }).send();
    }
  };

  public static handleNovacDgiiTrackStatus = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);
    const trackId = String(req.query.trackId || '');
    if (!trackId) {
      response.add_status(400).add_msg('Se requiere trackId').add_data({ code: 'TRACK_ID_REQUIRED' }).send();
      return;
    }

    try {
      const service = DgiiEcfService.getInstance();
      const result = await service.statusForRequest(trackId);
      response.add_status(200).add_msg('Estado consultado').add_data(result).send();
    } catch (error) {
      const safeError = error as any;
      response.add_status(502).add_msg('No fue posible consultar el estado DGII')
        .add_data({ code: safeError?.code || 'DGII_STATUS_ERROR', trackId }).send();
    }
  };

  public static handleNovacDgiiReconcile = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);
    const encf = String(req.query.encf || '');
    if (!encf) {
      response.add_status(400).add_msg('Se requiere e-NCF').add_data({ code: 'DOCUMENT_IDENTITY_REQUIRED' }).send();
      return;
    }

    try {
      const service = DgiiEcfService.getInstance();
      const result = await service.findTrackIdsForDocument(encf);
      response.add_status(200).add_msg('Consulta de recepción completada').add_data(result).send();
    } catch (error) {
      const safeError = error as any;
      const details = safeError?.dgiiDetails;
      console.error('DGII TrackId reconciliation failed', {
        code: safeError?.code || safeError?.name,
        status: safeError?.dgiiStatus,
        details,
      });
      response.add_status(502).add_msg('No fue posible consultar la recepción del e-CF')
        .add_data({
          code: safeError?.code || 'DGII_RECONCILIATION_ERROR',
          dgii_status: safeError?.dgiiStatus || null,
          dgii_details: details || null,
        }).send();
    }
  };

  public static handleNovacDgiiSummaryStatus = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);
    const params = req.body || {};
    const required = ['encf', 'rncemisor', 'securityCode'];
    if (required.some(key => params[key] === undefined || params[key] === null || String(params[key]).trim() === '')) {
      response.add_status(400).add_msg('Faltan datos para consultar el estado del resumen de factura de consumo.')
        .add_data({ code: 'RFCE_STATUS_PARAMETERS_REQUIRED' }).send();
      return;
    }

    try {
      const service = DgiiEcfService.getInstance();
      const result = await service.findSummaryStatusForDocument({
        encf: String(params.encf),
        rncemisor: String(params.rncemisor),
        securityCode: String(params.securityCode),
        rncComprador: params.rncComprador ? String(params.rncComprador) : undefined,
      });
      response.add_status(200).add_msg('Estado del resumen consultado').add_data(result).send();
    } catch (error) {
      const safeError = error as any;
      console.error('DGII RFCE status query failed', {
        code: safeError?.code || safeError?.name,
        status: safeError?.dgiiStatus,
      });
      response.add_status(502).add_msg('No fue posible consultar el estado del resumen en DGII.')
        .add_data({ code: safeError?.code || 'RFCE_STATUS_QUERY_FAILED', dgii_status: safeError?.dgiiStatus || null }).send();
    }
  };

  public static handleNovacDgiiFinalize = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);
    const requestId = randomUUID();
    try {
      const service = DgiiEcfService.getInstance();
      const result = await service.finalizeForRequest(req.body?.document, req.body?.prepared, req.body?.result);
      response.add_status(200).add_msg('Efectos posteriores procesados').add_data({ ...result, request_id: requestId }).send();
    } catch (error) {
      const safeError = error as any;
      console.error('DGII finalization failed', { request_id: requestId, code: safeError?.code || safeError?.name });
      response.add_status(502).add_msg('No se pudieron procesar los efectos posteriores del e-CF')
        .add_data({ request_id: requestId, code: safeError?.code || 'DGII_FINALIZATION_ERROR' }).send();
    }
  };

  public static handleNovacDgiiArchive = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);
    try {
      const document = req.body?.document;
      const prepared = req.body?.prepared;
      if (!document || !prepared) {
        response.add_status(400).add_msg('Faltan el documento y el XML firmado para archivarlo.')
          .add_data({ driveArchiveStatus: 'failed', code: 'ARCHIVE_PARAMETERS_REQUIRED' }).send();
        return;
      }

      const service = DgiiEcfService.getInstance();
      const result = await service.archiveForRequest(document, prepared);
      if (result.status === 'uploaded') {
        response.add_status(200).add_msg('XML almacenado en Google Drive').add_data({ driveArchiveStatus: 'uploaded' }).send();
      } else {
        response.add_status(502).add_msg('No se pudo almacenar el XML en Google Drive.')
          .add_data({ driveArchiveStatus: 'failed', code: 'DRIVE_ARCHIVE_FAILED', error: result.error }).send();
      }
    } catch (error: any) {
      console.error('DGII XML archive failed', { code: error?.code || error?.name });
      response.add_status(502).add_msg('No se pudo almacenar el XML en Google Drive.')
        .add_data({ driveArchiveStatus: 'failed', code: error?.code || 'DRIVE_ARCHIVE_FAILED' }).send();
    }
  };

  public static handleNovacDgiiFindXml = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);
    const encf = String(req.query.encf || '');
    if (!encf.trim()) {
      response.add_status(400).add_msg('Se requiere e-NCF para buscar el XML.')
        .add_data({ code: 'DOCUMENT_IDENTITY_REQUIRED' }).send();
      return;
    }

    try {
      const service = DgiiEcfService.getInstance();
      const file = await service.findEmittedXml(encf);
      if (!file) {
        response.add_status(404).add_msg('No se encontró el XML en la carpeta de Drive configurada.')
          .add_data({ code: 'DRIVE_XML_NOT_FOUND' }).send();
        return;
      }

      response.add_status(200).add_msg('XML encontrado en Google Drive')
        .add_data({ fileName: file.fileName, url: file.webViewLink }).send();
    } catch (error: any) {
      const status = error?.message?.includes('formato válido') ? 400 : 502;
      console.error('DGII XML lookup failed', { code: error?.code || error?.name });
      response.add_status(status).add_msg(error?.message || 'No se pudo buscar el XML en Google Drive.')
        .add_data({ code: status === 400 ? 'INVALID_ENCF' : 'DRIVE_XML_LOOKUP_FAILED' }).send();
    }
  };

  public static handleNovacDgiiReception = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);

    try {
      const dgiiReceptionService = DgiiReceptionService.getInstance();

      dgiiReceptionService
        .addToQueue(req.body)
        .then(resp => {
          const { success, message, data, ...res } = resp;

          // response.add_status(200).add_msg(message).add_data(data).send();
          response.add_status(200).add_msg('Solicitud procesada correctamente').add_data(data).send();
        })
        .catch(error => {
          console.error('error >>>', error);
          const { message, ...res } = error;

          response
            .add_status(500)
            .add_msg(message)
            .add_data({ ...res })
            .send();
        });
    } catch (error) {
      console.error(error);
      response.add_status(500).add_msg('Error procesando la solicitud').add_data({ error }).send();
    }
  };

  public static handleNovacDgiiValidateCommercialApproval = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);

    try {
      const dgiiCommercialApprovalService = DgiiCommercialApprovalService.getInstance();

      dgiiCommercialApprovalService
        .addToQueue(req.body)
        .then(resp => {
          const { success, message, data, ...res } = resp;

          response.add_status(200).add_msg('Solicitud procesada correctamente').add_data(data).send();
        })
        .catch(error => {
          console.error('error >>>', error);
          const { message, ...res } = error;

          response
            .add_status(400)
            .add_msg(message)
            .add_data({ ...res })
            .send();
        });
    } catch (error) {
      console.error(error);
      response.add_status(500).add_msg('Error procesando la solicitud').add_data({ error }).send();
    }
  };

  public static handleNovacDgiiTestAuthentication = async (req: Request, res: Response) => {
    const response = new ResponseApi(res);

    try {
      const dgiiAuthService = DgiiAuthService.getInstance();

      dgiiAuthService
        .testAuthentication()
        .then(resp => {
          response.add_status(200).add_msg('Test de autenticación exitoso').add_data(resp).send();
        })
        .catch(error => {
          console.error('error >>>', error);
          const { message, ...res } = error;

          response
            .add_status(500)
            .add_msg(message)
            .add_data({ ...res })
            .send();
        });
    } catch (error) {
      console.error(error);
      response.add_status(500).add_msg('Error procesando la solicitud').add_data({ error }).send();
    }
  };
}
