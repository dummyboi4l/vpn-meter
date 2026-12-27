const {JSDOM}=require('jsdom'),fs=require('fs'),assert=require('assert/strict');
const code=fs.readFileSync('windows/ui/app.js','utf8');
const {window:w}=new JSDOM(fs.readFileSync('windows/ui/index.html','utf8'),{runScripts:'outside-only'});
const out=[],d=w.document,send=v=>w.receive(v);
let time=Date.now();w.Date.now=()=>time;
w.ipc={postMessage:s=>out.push(JSON.parse(s))}; w.eval(code);
const cmd=c=>out.filter(v=>v.cmd===c),tick=()=>{time+=10000;send({tick:true,online:true,rx:0,tx:0,battery:false,metered:false})};
const click=id=>{const b=d.querySelector('[data-act="'+id+'"]');assert(b,id);b.click()};
send({ready:true,version:'2.2.0',login:false,saved:{cfg:{auto:true}}});
const route={ip:'192.0.2.1',country:'CH',client:'BlancVPN',node:'ZRH',warp:false,zapret:false};
const fresh=()=>send({routeResult:{...route}});
fresh(); tick(); assert.equal(cmd('update').length,1);
route.ip='192.0.2.2';fresh();tick();assert.equal(cmd('test').length,0);
function finish(){
 send({stage:'Задержка',sample:42,progress:.1});send({ping:42,jitter:3,stage:'Загрузка',sample:13,progress:.45});send({stage:'Загрузка',sample:8,progress:.6});
 assert(d.body.textContent.includes('8,00'));
 const {client,country,node,zapret}=route;
 send({finished:true,route:{...route},reading:{date:time,client,country,node,zapret,verified:true,complete:true,mode:'Полный',source:'Cloudflare',ping:42,jitter:3,down:8,up:1.5}});
 assert(!JSON.stringify(cmd('save').at(-1)).includes(route.ip));
}
for (const client of ['Happ','INCY']) {
 const n=cmd('test').length;route.client=client;fresh();tick();assert.equal(cmd('test').length,n+1);assert(cmd('test').at(-1).vpnOnly);finish();assert(d.body.textContent.includes(client));
}
route.client='Без VPN';fresh();tick();assert.equal(cmd('test').length,2);
route.zapret=true;fresh();tick();assert.equal(cmd('test').length,2);
assert(d.body.textContent.includes('Zapret'));send({click:'test'});assert.equal(cmd('test').length,3);finish();
assert(d.querySelector('.speed h1').textContent.includes('8,00'));
send({click:'history'});assert(d.body.textContent.includes('Zapret'));
click('csv');const csv=cmd('csv').at(-1).text;assert(csv.includes('Zapret')&&csv.includes('Happ')&&csv.includes('INCY'));assert(!csv.includes(route.ip));
click('page3');const toggle=d.querySelector('[data-id=updates]');assert(toggle.checked);toggle.click();
assert.equal(cmd('save').at(-1).data.cfg.updates,false);send({update:'Готово'});time+=86400000;tick();assert.equal(cmd('update').length,1);click('check');assert.equal(cmd('update').length,2);
console.log('PASS tray, live digits, automatic VPN tests, home opt-out, client switch, Zapret history, CSV, IP privacy, automatic and manual updates');
