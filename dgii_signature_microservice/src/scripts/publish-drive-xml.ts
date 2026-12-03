import GoogleDriveUtils from '../utils/typescript/google/google_drive.utils';

// Explicit operational command; never runs as part of startup or a build.
async function main() {
  if (!process.argv.includes('--confirm-anyone-reader')) {
    throw new Error('Se requiere --confirm-anyone-reader para compartir los XML existentes.');
  }
  const keys = ['EMITTED_FOLDER_ID', 'ACUSE_RECEIVED_FOLDER_ID', 'RECEIVED_FOLDER_ID',
    'ACUSE_EMITTED_FOLDER_ID', 'APPROVE_RECEIVED_FOLDER_ID'];
  const configuredKeys = keys.flatMap(key => [key, `DEV_${key}`]);
  const visited = new Set<string>();
  let timer: ReturnType<typeof setTimeout>;
  const drive = await Promise.race([
    GoogleDriveUtils.getInstance(),
    new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new Error('Google Drive no completó la autenticación en 30 segundos.')), 30000);
    }),
  ]).finally(() => clearTimeout(timer));
  let total = 0;
  for (const key of configuredKeys) {
    const folder = (process.env[key] || '').trim();
    if (!folder || folder === '.' || visited.has(folder)) continue;
    visited.add(folder);
    const count = await drive.publishFolderXml(folder);
    total += count;
    console.log(JSON.stringify({ folder_configuration: key, xml_reader_links: count }));
  }
  console.log(JSON.stringify({ configured_folders: visited.size, xml_reader_links: total }));
}
main().catch(error => {
  console.error(JSON.stringify({ error: error?.message || 'No se pudieron compartir los XML.' }));
  process.exit(1);
});
