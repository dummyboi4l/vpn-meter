const {JSDOM}=require('jsdom'),fs=require('fs'),assert=require('assert/strict');
function app(cfg) {
 const {window:w}=new JSDOM('<div id="app"></div>',{runScripts:'outside-only'});
 const out=[],d=w.document;
 let timer=Date.now();w.Date.now=()=>timer;
 w.ipc={postMessage:v=>out.push(JSON.parse(v))};w.eval(fs.readFileSync('windows/ui/app.js','utf8'));
 const send=v=>w.receive(v);
 const tick=(ms=5000,extra={})=>{timer+=ms;send({tick:true,online:true,battery:false,metered:false,rx:0,tx:0,...extra})};
 const click=id=>d.querySelector('[data-act="'+id+'"]').click();
 const cmd=c=>out.filter(v=>v.cmd===c);
 send({ready:true,version:"2.2.1-test.5",diagnostics:true,saved:{cfg:{updates:false,periodic:false,...cfg}}});
 return {w,d,send,tick,click,cmd};
}
const route={client:"Happ",ip:"192.0.2.1",country:"CH",node:"ZRH",warp:false,zapret:false};
const values={mode:"Полный",ping:111,jitter:45,up:3,down:11.42};
const reading={...values,date:Date.now(),verified:true,complete:true,client:"Happ",country:"CH",node:"ZRH",source:"Cloudflare",latencySource:"Cloudflare",downloadSource:"Cloudflare",uploadSource:"LibreSpeed · FRA"};
{
 const {d,send,tick,click,cmd}=app({auto:true});
 send({routeResult:route});click('test');
 send({stage:'Задержка',sample:200,progress:0.24});send({stage:'Задержка',sample:76,new:true,progress:0.1});
 assert.equal(d.querySelector('[role="progressbar"]').getAttribute('aria-valuenow'),'24');
 send({finished:true,changed:true,preview:values,route:{...route,ip:'192.0.2.2'}});
 assert.equal(cmd('save').at(-1).data.historyRows.length,0);
 assert(d.querySelector('.notice').textContent.includes('Сменился IP'));assert(d.querySelector('.hero').textContent.includes('11,42'));
 for(let i=3;i<9;i++){send({routeResult:{...route,ip:'192.0.2.'+i}});tick()}
 assert.equal(cmd('test').length,1);
 send({routeResult:{...route,ip:"192.0.2.8"}});tick();send({routeResult:route});tick();
 assert.equal(cmd('test').length,2);send({finished:true,reading,route});
 assert(!JSON.stringify(cmd('save')).includes("192.0.2."));
 click('page1');click('csv');assert(cmd("csv").at(-1).text.includes('Отдача · LibreSpeed · FRA'));
 click('page2');click('stability');send({stability:85});send({stability:null});assert(d.body.textContent.includes('1 из 2'));
 click('stop');send({finished:true,cancelled:true});click('page0');assert(d.querySelector('.hero').textContent.includes('11,42'));
 click('widget');click('test');send({finished:true,error:'Узел не ответил вовремя'});assert(d.querySelector('.notice').textContent.includes('вовремя'));
 click('test');send({finished:true,cancelled:true});click('test');send({finished:true,reading,route});assert.equal(cmd('save').at(-1).data.historyRows.length,2);
}
{
 const {d,send,tick,click,cmd}=app({auto:true});
 send({routeResult:route});click("test");
 send({finished:true,reading:{...reading,verified:false},route:{...route,ip:"",country:"",node:""},error:"Вне рейтинга"});
 send({routeResult:route});tick();assert.equal(cmd('test').length,1);
 assert(d.querySelector('.notice').textContent.includes('Вне рейтинга'));
 send({routeResult:{...route,client:"Без VPN"}});tick();assert.equal(cmd('test').length,1);
 send({routeResult:route});tick();assert.equal(cmd('test').length,2);tick(5000,{metered:true});assert.equal(cmd('stop').length,1);
}
{
 const {d,send,tick,click,cmd}=app({periodic:true,interval:15,cap:24});
 send({routeResult:route});tick(901000);send({routeResult:{...route,ip:"192.0.2.9"}});
 assert.equal(cmd('test').length,1);assert(cmd('test')[0].vpnOnly);assert.equal(cmd('test')[0].trigger,'Расписание');
 send({finished:true,cancelled:true});tick(901000);send({routeResult:route});assert.equal(cmd('test').length,1);
}
console.log('PASS: IP recovery and rotation, no duplicate jobs, preview excluded, phase sources, stability cancellation, tariff caps, metered stop, retry, widget errors');
