import express from 'express';
import http from 'http';
import { DgiiEcfService } from '@core/services/DgiiEcf.service'; // Importamos el servicio
import { DgiiController } from '@controllers/dgiiController';
import { DgiiAuthService } from '@core/services/DgiiAuth.service';
import { ENVIRONMENT } from 'dgii-ecf';
import GoogleDriveUtils from '@utils/typescript/google/google_drive.utils';
import { DgiiReceptionService } from '@core/services/DgiiReception.service';
import { DgiiCommercialApprovalService } from '@core/services/DgiiCommercialApproval.service';

if (process.env.ENV !== 'PROD') {
  printEnvironment(`DESARROLLO: ${ENVIRONMENT[process.env.ENV]}`);
  import('dotenv/config');
} else {
  printEnvironment('PRODUCCIÓN');
}

function printEnvironment(environment: string) {
  console.log('  ');
  console.log(' - - - - - - - - - - - - - - - - - - - - - - - - -');
  console.log(`  EJECUTANDO EN AMBIENTE DE ${environment}`);
  console.log(' - - - - - - - - - - - - - - - - - - - - - - - - -');
  console.log('  ');
}

const app = express();
const server = http.createServer(app);

// Inicializar los servicios DGII en orden correcto
DgiiAuthService.getInstance();
DgiiEcfService.getInstance();

DgiiReceptionService.getInstance();
DgiiCommercialApprovalService.getInstance();
GoogleDriveUtils.getInstance();

app.use(express.json({ limit: '10mb' }));

// Crear un router para manejar todas las rutas bajo /api/v1
const apiV1Router = express.Router();

// Refuse to process a durable document with a different fiscal identity.
apiV1Router.use('/novac-dgii', (req, res, next) => {
  const environment = req.header('X-DGII-Environment');
  const issuer = req.header('X-DGII-Issuer');
  const expectedEnvironment = ENVIRONMENT[process.env.ENV as keyof typeof ENVIRONMENT];
  if ((environment && environment !== process.env.ENV && environment !== expectedEnvironment) ||
      (issuer && issuer !== process.env.RNC_EMISOR)) {
    res.status(409).json({ message: 'El ambiente o emisor del trabajo no corresponde al servicio.',
      data: { code: 'DGII_CONTEXT_MISMATCH', transmissionStatus: 'not_started' } });
    return;
  }
  next();
});

// Definir la ruta novac-dgii dentro del router /api/v1
apiV1Router.post('/novac-dgii', DgiiController.handleNovacDgiiRequest);
apiV1Router.post('/novac-dgii/prepare', DgiiController.handleNovacDgiiPrepare);
apiV1Router.post('/novac-dgii/transmit', DgiiController.handleNovacDgiiTransmit);
apiV1Router.get('/novac-dgii/status', DgiiController.handleNovacDgiiTrackStatus);
apiV1Router.get('/novac-dgii/reconcile', DgiiController.handleNovacDgiiReconcile);
apiV1Router.post('/novac-dgii/summary-status', DgiiController.handleNovacDgiiSummaryStatus);
apiV1Router.post('/novac-dgii/finalize', DgiiController.handleNovacDgiiFinalize);
apiV1Router.post('/novac-dgii/archive', DgiiController.handleNovacDgiiArchive);
apiV1Router.get('/novac-dgii/xml', DgiiController.handleNovacDgiiFindXml);
apiV1Router.post('/novac-dgii-reception', DgiiController.handleNovacDgiiReception);
apiV1Router.post('/novac-dgii-validate-commercial-approval', DgiiController.handleNovacDgiiValidateCommercialApproval);
apiV1Router.get('/novac-dgii-test-authentication', DgiiController.handleNovacDgiiTestAuthentication);

// Usar el router con el prefijo /api/v1
app.use('/api/v1', apiV1Router);

// Iniciar el servidor
const port = process.env.PORT || 9091;
server.listen(port, () => {
  console.log(`Servidor escuchando en el puerto ${port}`);
});
