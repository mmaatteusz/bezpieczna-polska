// domutils 4 moved its type guards to domhandler. Restore the export used by
// cheerio-select 2 and css-select 5 until Cheerio supports the new adapter.
import {appendFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {createRequire} from 'node:module';

const entry=import.meta.resolve('domutils');
const adapter=await import(entry);
if(!adapter.isTag){
  const require=createRequire(entry);
  if(typeof require('domhandler').isTag!=='function')throw new Error('Missing DOM tag guard');
  appendFileSync(fileURLToPath(entry),"\nexport {isTag} from 'domhandler';\n");
}
