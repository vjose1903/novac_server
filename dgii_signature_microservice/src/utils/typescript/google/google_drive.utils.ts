import * as path from 'path';
import * as fs from 'fs';
import * as mime from 'mime-types';
import { google, drive_v3 } from 'googleapis';
import * as os from 'os';
import { ENVIRONMENT } from 'dgii-ecf';
import Queue from 'queue';

const rootDir = path.resolve(__dirname, '..', '..');
const apikeys = require(`${rootDir}/google_api_credentials.json`);
const SCOPE = ['https://www.googleapis.com/auth/drive'];

interface DriveFile {
  id: string;
}

class GoogleDriveUtils {
  private authorizationClient?: any;
  private drive?: drive_v3.Drive;
  private static instance: GoogleDriveUtils;
  private initialized: Promise<void>;
  private env: ENVIRONMENT;
  private uploadQueue: Queue;

  private constructor() {
    this.initialized = this.initialize();
    this.uploadQueue = new Queue({ concurrency: 1, autostart: true });
  }

  static async getInstance(): Promise<GoogleDriveUtils> {
    let isCreated = true;
    if (!GoogleDriveUtils.instance) {
      isCreated = false;
      console.log('\n\n------------------------ INICIALIZANDO INSTANCIA DE GOOGLE DRIVE UTILS ------------------------\n\n');
      GoogleDriveUtils.instance = new GoogleDriveUtils();

      console.log('\n\n------------------------ INSTANCIA DE GOOGLE DRIVE UTILS CREADA ------------------------\n\n');
    }

    if (isCreated) console.log('\n\n------------------------ INSTANCIA DE GOOGLE DRIVE UTILS YA HA SIDO CREADA PREVIAMENTE ------------------------\n\n');
    try {
      await GoogleDriveUtils.instance.initialized;
    } catch (error) {
      GoogleDriveUtils.instance = undefined as any;
      throw error;
    }
    return GoogleDriveUtils.instance;
  }

  private async initialize() {
    this.env = ENVIRONMENT[process.env.ENV as keyof typeof ENVIRONMENT];
    await this.authorize();
  }

  private async authorize(): Promise<void> {
    if (!this.authorizationClient) {
      this.authorizationClient = new google.auth.JWT({
        email: apikeys.client_email,
        key: apikeys.private_key,
        scopes: SCOPE,
      });

      await this.authorizationClient.authorize();
      google.options({ timeout: 30000 });
      this.drive = google.drive({ version: 'v3', auth: this.authorizationClient });
    }
  }

  private getDriveInstance(): drive_v3.Drive {
    if (!this.drive) {
      throw new Error('Drive no inicializado. El Singleton debería estar autorizado.');
    }
    return this.drive;
  }

  async ensureLinkReader(fileId: string): Promise<void> {
    const drive = this.getDriveInstance();
    const permissions = await drive.permissions.list({
      fileId, fields: 'permissions(id,type,role)', supportsAllDrives: true,
    });
    const existing = permissions.data.permissions?.find(permission => permission.type === 'anyone');
    if (existing?.role === 'reader') return;
    if (existing?.id) {
      await drive.permissions.update({
        fileId, permissionId: existing.id, supportsAllDrives: true,
        requestBody: { role: 'reader', allowFileDiscovery: false },
      });
    } else {
      await drive.permissions.create({
        fileId, supportsAllDrives: true,
        requestBody: { type: 'anyone', role: 'reader', allowFileDiscovery: false },
      });
    }
  }

  private async performUpload(folderId: string, fileContent: string, fileName: string): Promise<DriveFile> {
    const drive = this.getDriveInstance();
    if (!folderId || folderId === '.') {
      throw new Error(`El identificador de la carpeta de destino de Google Drive está vacío para el ambiente ${this.env}.`);
    }
    const escapedName = fileName.replace(/\\/g, '\\\\').replace(/'/g, "\\'");
    const existing = await drive.files.list({
      q: `name = '${escapedName}' and '${folderId}' in parents and trashed = false`,
      fields: 'files(id)',
      pageSize: 1,
      supportsAllDrives: true,
      includeItemsFromAllDrives: true,
    });
    const existingFileId = existing.data.files?.[0]?.id;
    const fileMetaData = { name: fileName, ...(existingFileId ? {} : { parents: [folderId] }) };
    const filePath = path.resolve(os.tmpdir(), fileName);

    try {
      console.log(`Procesando upload: ${fileName} (${this.uploadQueue.length} en cola)`);

      // Escribir el archivo en el directorio temporal del sistema
      await fs.promises.writeFile(filePath, fileContent);

      const mimeType = mime.lookup(filePath) || 'application/xml';
      const media = { body: fs.createReadStream(filePath), mimeType };

      // Usar promisify para convertir el callback a promesa
      const { data } = existingFileId
        ? await drive.files.update({ fileId: existingFileId, requestBody: fileMetaData, media, fields: 'id', supportsAllDrives: true })
        : await drive.files.create({ requestBody: fileMetaData, media, fields: 'id', supportsAllDrives: true });

      if (!data.id) throw new Error('Drive no devolvió el identificador del archivo.');
      await this.ensureLinkReader(data.id);

      console.log(' ');
      console.log('*****************************');
      console.log('*****************************');
      console.log('*****************************');
      console.log('ARCHIVO SUBIDO CORRECTAMENTE');
      console.log(`       ${fileName}`);
      console.log('*****************************');
      console.log('*****************************');
      console.log('*****************************');

      return data as DriveFile;
    } catch (error) {
      throw error;
    } finally {
      // Asegurar que el archivo temporal sea eliminado
      try {
        await fs.promises.unlink(filePath);
      } catch (err) {
        console.error(`Error al eliminar archivo temporal ${filePath}:`, err);
      }
    }
  }

  async uploadFile(folderId: string, fileContent: string, fileName: string): Promise<DriveFile> {
    return new Promise<DriveFile>((resolve, reject) => {
      this.uploadQueue.push(async () => {
        const maxAttempts = 4;
        for (let attempt = 1; attempt <= maxAttempts; attempt++) {
          try {
            const result = await this.performUpload(folderId, fileContent, fileName);
            resolve(result);
            return;
          } catch (error: any) {
            const status = Number(error?.code || error?.response?.status);
            const retryable = !status || status === 408 || status === 429 || status >= 500;
            if (!retryable || attempt === maxAttempts) {
              console.error(`Error en upload de ${fileName} (intento ${attempt}/${maxAttempts}):`, error);
              reject(error);
              return;
            }
            await new Promise(resolveDelay => setTimeout(resolveDelay, Math.min(1000 * (2 ** (attempt - 1)), 8000)));
          }
        }
      });
    });
  }

  async publishFolderXml(folderId: string): Promise<number> {
    const drive = this.getDriveInstance();
    let pageToken: string | undefined;
    let count = 0;
    do {
      const result = await drive.files.list({
        q: `'${folderId}' in parents and trashed = false`,
        fields: 'nextPageToken,files(id,name)', pageSize: 100,
        pageToken, supportsAllDrives: true, includeItemsFromAllDrives: true,
      });
      for (const file of result.data.files || []) {
        if (file.id && /\.xml$/i.test(file.name || '')) {
          await this.ensureLinkReader(file.id);
          count++;
        }
      }
      pageToken = result.data.nextPageToken || undefined;
    } while (pageToken);
    return count;
  }

  async checkFileExistence(folderId: string, fileName: string): Promise<any[]> {
    try {
      const drive = this.getDriveInstance();
      const escapedName = fileName.replace(/\\/g, '\\\\').replace(/'/g, "\\'");
      const query = `'${folderId}' in parents and name = '${escapedName}' and trashed = false`;
      const response = await drive.files.list({ q: query, fields: 'files(id,name,webViewLink)', pageSize: 10, supportsAllDrives: true, includeItemsFromAllDrives: true });
      return response.data.files || [];
    } catch (err) {
      throw err;
    }
  }

  async downloadFile(folderId: string, fileName: string): Promise<string | null> {
    if (!folderId || folderId === '.') {
      throw new Error(`El identificador de la carpeta de destino de Google Drive está vacío para el ambiente ${this.env}.`);
    }

    const matches = await this.checkFileExistence(folderId, fileName);
    const fileId = matches[0]?.id;
    if (!fileId) return null;

    const drive = this.getDriveInstance();
    const response = await drive.files.get(
      { fileId, alt: 'media', supportsAllDrives: true },
      { responseType: 'stream' }
    );

    return new Promise<string>((resolve, reject) => {
      const chunks: Buffer[] = [];
      response.data.on('data', (chunk: Buffer | string) => chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)));
      response.data.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
      response.data.on('error', reject);
    });
  }
}

export default GoogleDriveUtils;
