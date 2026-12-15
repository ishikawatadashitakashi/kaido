// usage: node render.js <url> <outdir> [frames comma list | all]
const {chromium}=require('playwright');const fs=require('fs');
(async()=>{const [url,out,which]=process.argv.slice(2);fs.mkdirSync(out,{recursive:true});
const b=await chromium.launch({args:['--use-gl=angle','--enable-unsafe-swiftshader']});const p=await b.newPage({viewport:{width:1080,height:1920}});
p.on('console',m=>console.log('page:',m.text()));p.on('pageerror',e=>console.log('ERR',e.message));
await p.goto(url);await p.waitForFunction('window.READY===true',null,{timeout:120000});
const N=await p.evaluate('TOTAL_FRAMES');console.log('frames',N,'miles',await p.evaluate('TOTAL_MILES'));
const list=(!which||which==='all')?[...Array(N).keys()]:which.split(',').map(Number);
for(const f of list){const d=await p.evaluate(f=>renderFrame(f),f);fs.writeFileSync(`${out}/${String(f).padStart(5,'0')}.jpg`,Buffer.from(d.split(',')[1],'base64'));}
await b.close();})();
