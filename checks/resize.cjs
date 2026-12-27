const assert=require('node:assert/strict');
const fs=require('node:fs');
const {JSDOM}=require('jsdom');
const messages=[];
const {window:w}=new JSDOM('<div id="app"></div>',{runScripts:'outside-only'});
w.ipc={postMessage:msg=>messages.push(JSON.parse(msg))};
w.eval(fs.readFileSync('windows/ui/app.js','utf8'));
const d=w.document;
const receive=v=>w.receive(v);
const sendClick=act=>d.querySelector('[data-act="'+act+'"]').click();
const last=()=>messages.at(-1);
const mode="Полный";
receive({ready:true,version:'2.2.1-test.3',saved:{cfg:{mode}},diagnostics:true});
const begin={ip:'192.0.2.123',client:'Happ',country:'CH',warp:false};
receive({routeResult:begin});
for(const view of ['panel','widget']){
  if(view==='widget')sendClick('widget');
  for(const direction of ['nw','se','n','s','e','w','ne','sw']){
    const target=d.querySelector('[data-resize="'+direction+'"]');
    assert(target);
    target.dispatchEvent(new w.MouseEvent('mousedown',{bubbles:true,button:0,cancelable:true}));
    assert.deepEqual(last(),{cmd:'resize',edge:direction});
  }
}
sendClick('test');
receive({stage:'Загрузка',sample:12,progress:.4});
receive({stage:'Загрузка',sample:8,progress:.5});
receive({stage:'Отдача',sample:2,progress:.75});
receive({finished:true,route:{...begin,ip:'192.0.2.222'},reading:{client:'Happ',country:'CH',node:'ZRH',mode,date:Date.now(),down:8,up:2,ping:100,jitter:50,source:'Cloudflare',verified:false,complete:true},error:'IP не подтверждён. Вне рейтинга.'});
const graphs=[...d.querySelectorAll('.metric .spark-line')];
assert.equal(graphs.length,2);
for(const graph of graphs) assert(!graph.hasAttribute('stroke-dasharray'), 'saved graphs stay solid');
sendClick('panel');
assert(d.querySelector('.notice').textContent.includes('IP не подтверждён'));
assert(d.querySelector('.history').textContent.includes('8,00'));
assert(!JSON.stringify(messages.findLast(m=>m.cmd==='save')).includes('192.0.2'));
receive({click:'test'});
assert(!d.querySelector('[data-resize]'));
console.log('PASS: eight resize handles in both views, fixed-size tray popup, accepted graphs and route warning preserved');
