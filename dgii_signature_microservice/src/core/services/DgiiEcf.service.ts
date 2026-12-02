import { withDgiiDeadline, assertDgiiRequestActive } from './DgiiRequestContext';
import ECF, { ENVIRONMENT, Signature, Transformer, getCodeSixDigitfromSignature, generateFcQRCodeURL, convertECF32ToRFCE, generateEcfQRCodeURL } from 'dgii-ecf';
import { TrackStatusEnum, TrackingStatusResponse, InvoiceSummaryResponse, InvoiceResponse } from 'dgii-ecf/dist/networking/types';
import { getProperty, hasValue, isEmpty, retryUntil } from '../../utils/typescript/functions';
import { customerDirectoryCache } from '../../utils/typescript/cache.utils';
import Queue from 'queue';
import { ParseDocument } from '@utils/typescript/parseDocument';
import { FacturaI } from '@core/types/factura.types';
import { NotaI } from '@core/types/notas.types';
import { EcfXmlJson } from '@core/types/xml/xml_json';
import { codigo_modificacion_labelE, num_codigo_modificacion_to_label, tipoComprobanteE } from '@core/constants/factura.const';
import { rootElNameE } from '@core/constants/xml.const';
import { codigo_rechazo_dgiiE, QrUrlDgiiData } from '@core/constants/dgii.const';
import { DgiiAuthService } from './DgiiAuth.service';
import GoogleDriveUtils from '@utils/typescript/google/google_drive.utils';
import { resolveFolderId } from '@utils/typescript/folder.utils';

export class DgiiEcfService {
  private static instance: DgiiEcfService;
  private authService: DgiiAuthService;
  private googleDrive: GoogleDriveUtils;

  private queue: Queue;
  private ready: Promise<void>;
  private environment: any;
  private transformer: Transformer;
  private env: ENVIRONMENT;
  private emitted_folder: string;
  private acuse_recepcion_folder: string;
  private rnc_emisor: string;

  private jsonData: FacturaI | NotaI;

  // Getters dinámicos para obtener siempre las referencias actualizadas
  private get ecf(): ECF {
    return this.authService.ecf;
  }

  private get signature(): Signature {
    return this.authService.signature;
  }

  private get isFCLessThan250K() {
    return this.jsonData.TipoeCF == tipoComprobanteE.factura_de_consumo && (this.jsonData as FacturaI).total_factura < 250000;
  }

  private constructor(private readonly isolatedRequest = false) {
    this.ready = this.initialize();
  }

  public static getInstance(): DgiiEcfService {
    let isCreated = true;
    if (!DgiiEcfService.instance) {
      DgiiEcfService.instance = new DgiiEcfService();
      isCreated = false;
    }

    if (isCreated) console.log('\n\n------------------------ INSTANCIA DE DGII ECF SERVICE YA HA SIDO CREADA PREVIAMENTE ------------------------\n\n');
    return DgiiEcfService.instance;
  }

  private async initialize() {
    if (!this.isolatedRequest) this.queue = new Queue({ concurrency: 3, autostart: true });
    this.environment = process.env;
    this.emitted_folder = resolveFolderId(this.environment, 'EMITTED_FOLDER_ID');
    this.acuse_recepcion_folder = resolveFolderId(this.environment, 'ACUSE_RECEIVED_FOLDER_ID');
    this.rnc_emisor = this.environment.RNC_EMISOR;

    this.authService = DgiiAuthService.getInstance();
    await this.authService.ensureReady();

    this.transformer = new Transformer();

    this.env = ENVIRONMENT[this.environment.ENV as keyof typeof ENVIRONMENT];
  }

  public async firmarYEnviarXML() {
    return new Promise<{ success: boolean; message?: any; data?: any }>(async (resolve, reject) => {
      try {
        const prepared = await this.prepareSignedDocument(this.jsonData);
        resolve(await this.transmitPreparedDocument(this.jsonData, prepared, true));
      } catch (error) {
        const raw_msg = this.getMessage(error);
        const msg = hasValue(raw_msg) ? `DGII mensaje: ${raw_msg}` : 'Error al firmar y enviar el XML.';
        const secuenciaUtilizada = this.esRechazoPorSecuenciaUtilizada(error);
        reject({
          success: false,
          message: msg,
          ...error,
          secuenciaUtilizada,
          sequenceStatus: secuenciaUtilizada ? 'used' : 'unknown',
        });
      }
    });
  }

  public async prepareSignedDocument(jsonData: FacturaI | NotaI) {
    this.jsonData = jsonData;

    const { factura, parser } = this.convertToEcfXmlJson();
    const fileName = `${this.environment.RNC_EMISOR}${jsonData.numero_comprobante}.xml`;
    const qrData = this.initializeQrData(factura, parser);
    const { signedXml, signedExtendedXml } = await this.signDocuments(factura, qrData);
    const qrUrlDgii = this.generateQrUrl(qrData, factura, parser);

    return {
      signedXml,
      signedExtendedXml,
      fiscalContext: { environment: this.env, issuer: this.rnc_emisor },
      fileName,
      qrData,
      qr_url_dgii: qrUrlDgii,
      fechaHoraFirma: factura.ECF.FechaHoraFirma,
      testEcfSequenceExpiry: parser.testEcfSequenceExpiry,
      securityCode: qrData.codigoseguridad,
      razon: factura.ECF.InformacionReferencia?.CodigoModificacion
        ? codigo_modificacion_labelE[num_codigo_modificacion_to_label[`_${factura.ECF.InformacionReferencia.CodigoModificacion}`]]
        : undefined,
    };
  }

  public async transmitPreparedDocument(jsonData: FacturaI | NotaI, prepared: any, awaitValidation = false) {
    this.assertPreparedContext(prepared);
    this.jsonData = jsonData;
    if (!prepared.signedXml || !prepared.qr_url_dgii || !prepared.fechaHoraFirma ||
        !prepared.securityCode || !prepared.fileName ||
        prepared.qrData?.encf !== jsonData.numero_comprobante) {
      throw Object.assign(new Error('Los datos de firma persistidos están incompletos o corresponden a otro comprobante.'),
        { code: 'SIGNED_METADATA_INVALID', transmissionStatus: 'not_started' });
    }
    try {
      await this.authService.validateToken();
    } catch (error) {
      const authError: any = error instanceof Error ? error : new Error('No fue posible autenticar con DGII.');
      authError.code = 'DGII_AUTH_ERROR';
      authError.transmissionStatus = 'not_started';
      throw authError;
    }
    assertDgiiRequestActive();
    const sendResponse = await this.sendDocument(prepared.signedXml, prepared.fileName);
    // The durable Rails worker must persist a TrackId before polling it. Keep
    // the old synchronous behavior only for the legacy endpoint.
    const validatedResponse = awaitValidation ? await this.validateSendResponse(sendResponse) : sendResponse;

    const driveArchive = awaitValidation ? await this.archivePreparedFiles(prepared) : { status: 'pending', error: undefined };
    if (awaitValidation) {
      const parser = new ParseDocument(jsonData);
      parser.parse();
      this.sendToCustomerInBackground(parser, validatedResponse, prepared.signedXml, prepared.fileName);
    }

    const data = {
      ...this.buildResponseData(prepared, validatedResponse),
      driveArchiveStatus: driveArchive.status,
      driveArchiveError: driveArchive.error,
    };
    return { success: true, data, message: this.getMessage(validatedResponse) };
  }

  public async archiveForRequest(jsonData: FacturaI | NotaI, prepared: any) {
    const service = new DgiiEcfService(true);
    await service.ready;
    service.assertPreparedContext(prepared);
    service.jsonData = jsonData;
    return service.archivePreparedFiles(prepared);
  }

  public async findEmittedXml(encf: string): Promise<{ fileName: string; webViewLink: string } | null> {
    await this.ready;
    const normalizedEncf = String(encf || '').trim().toUpperCase();
    if (!/^E\d{12}$/.test(normalizedEncf)) throw new Error('El e-NCF no tiene un formato válido.');
    if (!this.emitted_folder) {
      const folderVariable = this.environment.ENV === 'DEV' ? 'DEV_EMITTED_FOLDER_ID' : 'EMITTED_FOLDER_ID';
      throw new Error(`Falta configurar ${folderVariable} con una carpeta de Google Drive válida para ${this.environment.ENV}.`);
    }

    this.googleDrive = await GoogleDriveUtils.getInstance();
    const fileName = `${this.rnc_emisor}${normalizedEncf}.xml`;
    const [file] = await this.googleDrive.checkFileExistence(this.emitted_folder, fileName);
    if (!file?.id) return null;
    await this.googleDrive.ensureLinkReader(file.id);
    const webViewLink = file.webViewLink || `https://drive.google.com/open?id=${encodeURIComponent(file.id)}`;
    return { fileName, webViewLink };
  }

  public async prepareForRequest(jsonData: FacturaI | NotaI) {
    const service = new DgiiEcfService(true);
    await service.ready;
    return service.prepareSignedDocument(jsonData);
  }

  public async transmitForRequest(jsonData: FacturaI | NotaI, prepared: any) {
    return withDgiiDeadline(async () => {
      const service = new DgiiEcfService(true);
      await service.ready;
      return service.transmitPreparedDocument(jsonData, prepared);
    }, 80000);
  }

  public async statusForRequest(trackId: string) {
    return withDgiiDeadline(async () => {
      await this.ready;
      await this.authService.validateToken();
      return this.ecf.statusTrackId(trackId);
    }, 65000);
  }

  public async findTrackIdsForRequest(encf: string) {
    return withDgiiDeadline(async () => {
      await this.ready;
      await this.authService.validateToken();
      try {
        const result = await this.ecf.trackStatuses(this.environment.RNC_EMISOR, encf);
        const records = Array.isArray(result) ? result : result ? [result] : null;
        if (!records || records.some(item => !item || typeof item !== 'object' || !item.trackId)) {
          throw Object.assign(new Error('Respuesta de TrackIds no reconocida.'), { code: 'INVALID_TRACK_RESPONSE' });
        }
        return records;
      } catch (error: any) {
        const status = Number(error?.status || error?.response?.status);
        const body = error?.response?.data || error?.data || error;
        const state = String(body?.estado || '').trim().toLowerCase().replace(/[.]$/, '');
        const message = String(body?.mensaje || error?.message || '').trim().toLowerCase();
        // Some SDK versions throw only DGII's body and omit the HTTP status.
        if (state === 'trackid no encontrado' ||
            (status === 400 && /^trackid no encontrado[.]?$/.test(message))) return [];
        throw error;
      }
    }, 65000);
  }

  public async findSummaryStatusForRequest(params: {
    encf: string;
    rncemisor: string;
    securityCode: string;
    rncComprador?: string;
  }) {
    await this.ready;
    await this.authService.validateToken();
    return this.ecf.inquiryStatus(
      params.rncemisor,
      params.encf,
      params.rncComprador,
      params.securityCode
    );
  }

  public async findSummaryStatusForDocument(params: {
    encf: string;
    rncemisor: string;
    securityCode: string;
    rncComprador?: string;
  }) {
    return withDgiiDeadline(async () => {
      const service = new DgiiEcfService(true);
      await service.ready;
      return service.findSummaryStatusForRequest(params);
    }, 65000);
  }

  public async findTrackIdsForDocument(encf: string) {
    const service = new DgiiEcfService(true);
    await service.ready;
    return service.findTrackIdsForRequest(encf);
  }

  public async finalizeForRequest(jsonData: FacturaI | NotaI, prepared: any, result: any) {
    return withDgiiDeadline(async () => {
      const service = new DgiiEcfService(true);
      await service.ready;
      service.assertPreparedContext(prepared);
      service.jsonData = jsonData;
      const { parser } = service.convertToEcfXmlJson();
      if (!parser.rnc_comprador || service.isFCLessThan250K || result?.estado === TrackStatusEnum.REJECTED) {
        return { deliveryStatus: 'not_applicable' };
      }

      await service.authService.validateToken();
      service.googleDrive = await GoogleDriveUtils.getInstance();
      const deliveryStatus = await service.sendToCustomer(parser, prepared.signedXml, prepared.fileName);
      return { deliveryStatus };
    }, 65_000);
  }

  private esRechazoPorSecuenciaUtilizada(error: any): boolean {
    const data = error?.data || error?.response?.data;
    const mensajes = data?.mensajes || error?.mensajes || [];

    return mensajes.some((mensaje: any) => String(mensaje?.codigo) === codigo_rechazo_dgiiE.e_ncf_y_codigo_seguridad_utilizados);
  }

  private initializeQrData(factura: EcfXmlJson, parser: ParseDocument): QrUrlDgiiData {
    return {
      rncemisor: this.environment.RNC_EMISOR,
      encf: parser.eNCF,
      montototal: factura.ECF.Encabezado.Totales.MontoTotal,
      env: this.env,
    };
  }

  private async signDocuments(factura: EcfXmlJson, qr_url_dgii_data: QrUrlDgiiData): Promise<{ signedXml: string; signedExtendedXml: string }> {
    const xml = this.transformer.json2xml(factura);
    let signedXml = this.signature.signXml(xml, rootElNameE.ECF);
    qr_url_dgii_data.codigoseguridad = getCodeSixDigitfromSignature(signedXml);

    let signedExtendedXml = '';

    if (this.isFCLessThan250K) {
      const { xml: rfcXml } = convertECF32ToRFCE(signedXml);
      signedExtendedXml = signedXml;

      // La tabla de formas de pago es opcional en el RFCE. Se conserva en el
      // ECF extendido, pero se omite del resumen enviado a la DGII.
      const rfceJson = this.transformer.xml2Json(rfcXml) as any;
      if (rfceJson?.RFCE?.Encabezado?.IdDoc) {
        delete rfceJson.RFCE.Encabezado.IdDoc.TablaFormasPago;
      }
      signedXml = this.signature.signXml(
        this.transformer.json2xml(rfceJson),
        rootElNameE.RFCE
      );
    }

    return { signedXml, signedExtendedXml };
  }

  private async sendDocument(signedXml: string, fileName: string): Promise<any> {
    // A reception POST is attempted once. Authentication is checked before it.
    return this.isFCLessThan250K
      ? this.ecf.sendSummary(signedXml, fileName)
      : this.ecf.sendElectronicDocument(signedXml, fileName);
  }

  private assertPreparedContext(prepared: any): void {
    const context = prepared?.fiscalContext || {
      environment: prepared?.qrData?.env, issuer: prepared?.qrData?.rncemisor,
    };
    if (context.environment !== this.env || String(context.issuer) !== String(this.rnc_emisor)) {
      throw Object.assign(new Error('El ambiente o emisor del XML no corresponde al servicio DGII actual.'),
        { code: 'DGII_CONTEXT_MISMATCH', transmissionStatus: 'not_started' });
    }
  }

  private isAuthenticationError(error: any): boolean {
    if (!error) return false;

    const errorMessage = error?.message?.toLowerCase() || '';
    const authKeywords = ['unauthorized', '401', 'token', 'expired', 'authentication', 'autenticación'];

    return authKeywords.some(keyword => errorMessage.includes(keyword));
  }

  private isCode03CertificateError(error: any): boolean {
    if (!error || !error.mensajes) return false;

    // Verificar si algún mensaje tiene el código '03' y el texto específico
    return error.mensajes.some((mensaje: any) => mensaje.codigo === '03' && mensaje.valor === 'El certificado utilizado no es válido, favor validar su composición y volver a intentarlo.');
  }

  private generateQrUrl(qr_url_dgii_data: QrUrlDgiiData, factura: EcfXmlJson, parser: ParseDocument): string {
    if (this.isFCLessThan250K) {
      return generateFcQRCodeURL(qr_url_dgii_data.rncemisor, qr_url_dgii_data.encf, qr_url_dgii_data.montototal, qr_url_dgii_data.codigoseguridad, qr_url_dgii_data.env);
    } else {
      qr_url_dgii_data.rncComprador = factura.ECF.Encabezado?.Comprador?.RNCComprador || '';
      qr_url_dgii_data.fechaEmision = parser.fecha_emision;
      qr_url_dgii_data.fechaFirma = factura.ECF.FechaHoraFirma;

      return generateEcfQRCodeURL(
        qr_url_dgii_data.rncemisor,
        qr_url_dgii_data.rncComprador,
        qr_url_dgii_data.encf,
        qr_url_dgii_data.montototal.toString(),
        qr_url_dgii_data.fechaEmision,
        qr_url_dgii_data.fechaFirma,
        qr_url_dgii_data.codigoseguridad,
        qr_url_dgii_data.env
      );
    }
  }

  private async archivePreparedFiles(prepared: any): Promise<{ status: 'uploaded' | 'failed'; error?: string }> {
    try {
      if (!prepared?.signedXml || !prepared?.fileName) {
        throw new Error('No está disponible el XML firmado para archivarlo.');
      }
      if (!this.emitted_folder) {
        const folderVariable = this.environment.ENV === 'DEV' ? 'DEV_EMITTED_FOLDER_ID' : 'EMITTED_FOLDER_ID';
        throw new Error(`Falta configurar ${folderVariable} con una carpeta de Google Drive válida para ${this.environment.ENV}.`);
      }

      this.googleDrive = await GoogleDriveUtils.getInstance();
      await this.googleDrive.uploadFile(this.emitted_folder, prepared.signedXml, prepared.fileName);

      if (prepared.signedExtendedXml) {
        const extendedFileName = prepared.fileName.replace('.xml', '_ext.xml');
        await this.googleDrive.uploadFile(this.emitted_folder, prepared.signedExtendedXml, extendedFileName);
      }

      return { status: 'uploaded' };
    } catch (error: any) {
      const message = error?.message || 'Falló el almacenamiento del XML en Google Drive.';
      console.error('No se pudo archivar el XML firmado en Google Drive:', message);
      return { status: 'failed', error: message };
    }
  }

  /**
   * Ejecuta el envío al comprador en background sin bloquear la respuesta
   */
  private sendToCustomerInBackground(parser: ParseDocument, response: any, signedXml: string, fileName: string): void {
    if (!parser.rnc_comprador || this.isFCLessThan250K || getProperty(response, 'estado') === TrackStatusEnum.REJECTED) return;

    // Ejecutar en el siguiente tick para no bloquear
    setImmediate(async () => {
      try {
        await this.sendToCustomer(parser, signedXml, fileName);
      } catch (error) {
        console.error('Error al enviar documento al comprador (background):', error);
      }
    });
  }

  private async sendToCustomer(parser: ParseDocument, signedXml: string, fileName: string): Promise<'completed' | 'not_applicable'> {
    // Usa el cache centralizado para evitar llamadas repetidas a DGII
    const responseCustomerDirectory = await customerDirectoryCache.getOrFetch({
      key: parser.rnc_comprador,
      fetcher: () => this.ecf.getCustomerDirectory(parser.rnc_comprador),
    });

    if (responseCustomerDirectory.length > 0 && this.env === ENVIRONMENT.PROD) {
      const buyerHost = responseCustomerDirectory[0].urlRecepcion;

      if (buyerHost) {
        const acuseRecepcion = (await this.ecf.sendElectronicDocument(signedXml, fileName, buyerHost)) as string;
        const acuseFileName = fileName.replace(this.rnc_emisor, `${parser.rnc_comprador}`);

        this.googleDrive.uploadFile(this.acuse_recepcion_folder, acuseRecepcion, acuseFileName).catch(error => console.error('Error al subir acuse de recepción:', error));
        return 'completed';
      }
    }

    return 'not_applicable';
  }

  private buildResponseData(prepared: any, response: any): any {
    // Representation data belongs to the signed artifact, never to send time.
    return {
      fecha_hora_firma: prepared.fechaHoraFirma,
      security_code: prepared.securityCode,
      xml_file_name: prepared.fileName,
      qr_url_dgii: prepared.qr_url_dgii,
      razon: prepared.razon,
      secuenciaUtilizada: getProperty(response, 'secuenciaUtilizada') === true,
      estado: getProperty(response, 'estado') || null,
      trackId: getProperty(response, 'trackId') || null,
    };
  }

  getMessage(response: TrackingStatusResponse | InvoiceSummaryResponse | InvoiceResponse) {
    if (isEmpty(response?.mensajes)) return '';

    const message_from_send = response.mensajes.reduce((acc, curr) => {
      const valor = getProperty(curr, 'valor');
      acc += `${acc.length > 0 ? ', ' : ''}${typeof curr === 'string' ? curr : valor}`;

      return acc;
    }, '');

    return message_from_send;
  }

  validateSendResponse(sendResponse: any) {
    return new Promise<TrackingStatusResponse | InvoiceSummaryResponse | InvoiceResponse>((resolve, reject) => {
      try {
        if (!('trackId' in sendResponse)) {
          resolve(sendResponse);
          return;
        }

        // Usar retryUntil con backoff exponencial para respuestas más rápidas
        retryUntil({
          task: () => this.ecf.statusTrackId(sendResponse.trackId),
          retryWhen: (response: TrackingStatusResponse) => response.estado === TrackStatusEnum.IN_PROCESS,
          onSuccess: resolve,
          // Si ya existe TrackId, el envio fue aceptado por DGII aunque
          // falle la consulta posterior del estado. No reutilizar el e-NCF.
          onError: () => reject({
            success: false,
            message: 'Error al obtener el estado de la factura.',
            secuenciaUtilizada: Boolean(sendResponse.trackId),
            data: { trackId: sendResponse.trackId, secuenciaUtilizada: Boolean(sendResponse.trackId) },
          }),
          delayBetweenRetries: 200,
          retryMax: 15,
          useBackoff: true,
          maxBackoffDelay: 2000,
        });
      } catch (error) {
        reject({
          success: false,
          message: error.message || 'Error al obtener el estado de la factura.',
          secuenciaUtilizada: Boolean(sendResponse.trackId),
          data: { trackId: sendResponse.trackId, secuenciaUtilizada: Boolean(sendResponse.trackId) },
        });
      }
    });
  }

  convertToEcfXmlJson(): { factura: EcfXmlJson; parser: ParseDocument } {
    const parser = new ParseDocument(this.jsonData);
    const factura: EcfXmlJson = parser.parse();
    return { factura, parser };
  }

  public async addToQueue(jsonData: any) {
    await this.ready;

    return new Promise<{ success: boolean; message?: any; data?: any }>((resolve, reject) => {
      this.queue.push(async () => {
        // The singleton only schedules work. Each invoice gets its own mutable
        // request context, so concurrent signatures cannot overwrite jsonData.
        const requestService = new DgiiEcfService(true);
        try {
          await requestService.ready;
          requestService.jsonData = jsonData;
          resolve(await requestService.firmarYEnviarXML());
        } catch (error) {
          reject(requestService.normalizeSendError(error));
        }
      });
    });
  }

  private normalizeSendError(error: any): any {
    const data = error?.data || error?.response?.data;
    const messages = Array.isArray(data?.mensajes) ? data.mensajes : Array.isArray(error?.mensajes) ? error.mensajes : [];
    const sequenceUsed = this.esRechazoPorSecuenciaUtilizada(error) || Boolean(error?.trackId || data?.trackId);

    return {
      success: false,
      code: error?.code || error?.cause?.code || 'DGII_SEND_ERROR',
      message: this.getMessage(error) || 'No fue posible completar el envío a DGII.',
      httpStatus: error?.httpStatus || error?.status || error?.response?.status ||
        (['ECONNABORTED', 'ETIMEDOUT', 'UND_ERR_CONNECT_TIMEOUT'].includes(error?.code || error?.cause?.code) ? 504 : undefined),
      trackId: error?.trackId || data?.trackId || null,
      mensajes: messages.map((item: any) => ({ codigo: item?.codigo, valor: item?.valor })),
      secuenciaUtilizada: sequenceUsed,
      sequenceStatus: sequenceUsed ? 'used' : 'unknown',
      retryable: !error?.response || error?.response?.status >= 500,
    };
  }
}
