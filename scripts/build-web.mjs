import { copyFile, mkdir, readFile, writeFile } from 'node:fs/promises';

const html = await readFile('index.html', 'utf8');
if (!html.includes('mobile-bridge.js')) {
  throw new Error('index.html must load the Capacitor auth bridge');
}
await mkdir('www/assets', { recursive: true });
await writeFile('www/index.html', html);
await copyFile('mobile-bridge.js', 'www/mobile-bridge.js');
await copyFile('assets/icon.png', 'www/assets/icon.png');
