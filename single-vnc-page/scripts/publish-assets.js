import { mkdir, readFile, readdir, rename, unlink, writeFile } from 'node:fs/promises';
import { resolve, join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { Script } from 'node:vm';

// The Haskell pages load one classic script and one stylesheet at fixed URLs.
// Refuse output that needs additional files instead of publishing a broken page.
const entries = (await readdir('dist')).sort();
if (entries.join(',') !== 'index.css,index.html,index.js') {
  throw new Error('Expected standalone index.js/index.css output; additional runtime assets require updating frontend integration.');
}

const javascript = await readFile('dist/index.js');
const stylesheet = await readFile('dist/index.css');
if (!javascript.toString().trim() || !stylesheet.toString().trim()) {
  throw new Error('Console JavaScript and CSS must both be nonempty.');
}
new Script(javascript.toString(), { filename: 'vnc.js' });

const destination = resolve(process.argv[2] ?? '../frontend-server/static');
const assets = [
  { directory: 'js', name: 'vnc.js', contents: javascript },
  { directory: 'css', name: 'vnc.css', contents: stylesheet },
];
const pending = [];
try {
  // Finish validation and prepare both files before replacing either asset.
  for (const asset of assets) {
    const directory = join(destination, asset.directory);
    await mkdir(directory, { recursive: true });
    const temporary = join(directory, `.${asset.name}.${randomUUID()}.tmp`);
    pending.push({ temporary, target: join(directory, asset.name) });
    await writeFile(temporary, asset.contents, { flag: 'wx', mode: 0o644 });
  }
  for (const asset of pending) {
    await rename(asset.temporary, asset.target);
  }
} finally {
  for (const asset of pending) {
    await unlink(asset.temporary).catch(error => {
      if (error.code !== 'ENOENT') throw error;
    });
  }
}
