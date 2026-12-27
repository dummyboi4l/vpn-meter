const { JSDOM } = require("jsdom");
const fs = require("fs"), assert = require("assert/strict");
function scenario(cfg = {}, background = false) {
  const { window: w } = new JSDOM('<div id="app"></div>', {runScripts:"outside-only"});
  const d = w.document, out = [];
  let timer = Date.now();
  w.Date.now = () => timer;
  w.ipc = {postMessage: x => out.push(JSON.parse(x))};
  w.eval(fs.readFileSync("windows/ui/app.js", "utf8"));
  const send = v => w.receive(v);
  const cmd = k => out.filter(x => x.cmd === k);
  const tick = (ms=5000, extra={}) => {
    timer += ms;
    send({tick:true, online:true, metered:false, battery:false, rx:0, tx:0,...extra});
  };
  send({ready:true, background, version:"2.2.1-test.6",
    saved:{cfg:{updates:false,periodic:false,...cfg}}});
  return {w,d,send,cmd,tick};
}
const route = {client:"Happ", country:"CH", node:"ZRH", ip:"192.0.2.1"};
{
  const {w,d,send,cmd} = scenario({},true);
  send({routeResult:route});
  assert.equal(d.querySelector("#app").childElementCount,0);
  send({click:"panel"});
  d.querySelector('[data-act="test"]').click();
  const queue = [];
  w.requestAnimationFrame = f => queue.push(f);
  for(let i=0;i<40;i++) send({stage:"Загрузка",sample:3.25,progress:0.5});
  assert.equal(queue.length,1);
  assert.equal(cmd("tip").filter(x=>x.value.includes("3,25")).length,1);
  send({hidden:true});
  const before = d.body.innerHTML;
  queue.shift()(123);
  send({finished:true,route,reading:{date:Date.now(),client:"Happ",mode:"Полный",down:8.72,ping:90}});
  assert.equal(d.body.innerHTML,before);
  assert.equal(cmd("save").at(-1).data.historyRows.length,1);
  send({click:"panel"});
  assert(d.querySelector(".hero").textContent.includes("8,72"));
  w.close();
}
console.log("PASS hidden window, IPC, tray deduplication, coalesced rendering");
{
  const {w,send,cmd,tick} = scenario({auto:true,delay:3},true);
  send({routeResult:route});
  send({routeResult:{...route,ip:"192.0.2.2"}});
  tick(600000,{resumed:true});
  assert.equal(cmd("test").length,0);
  tick();
  assert.equal(cmd("route").length,2);
  send({routeResult:{...route,client:"Без VPN"}});
  tick();
  assert.equal(cmd("test").length,0);
  tick(5000,{online:false});
  send({routeResult:route});
  tick(5000,{online:true});
  tick();
  send({routeResult:route});
  tick();
  assert.equal(cmd("test").length,1);
  send({finished:true,cancelled:true});
  for(let n=0;n<17280;n++) {
    const old=cmd("test").length;
    tick();
    if(n%6===0) send({routeResult:route});
    assert.equal(cmd("test").length,old);
  }
  assert.equal(cmd("test").length,1);
  assert(cmd("route").length<3000);
  assert(cmd("tip").length<15);
  w.close();
}
console.log("PASS sleep, stale jobs, offline recovery and 24 simulated hours");
