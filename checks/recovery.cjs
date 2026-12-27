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
  send({ready:true, background, version:"2.2.1-test.8",
    saved:{cfg:{updates:false,periodic:false,...cfg}}});
  return {w,d,send,cmd,tick};
}

const route={client:"Happ",country:"CH",node:"ZRH",ip:"192.0.2.15"};
{
  const {w,d,send,tick,cmd}=scenario();
  send({routeResult:route});
  d.querySelector('[data-act="ip"]').click();
  assert(d.querySelector(".ip"));
  tick(5000,{pathChange:true});
  assert(!d.querySelector(".ip"),"old address still displayed after route change");
  assert(d.querySelector('[data-act="ip"]').disabled);
  tick();
  send({routeResult:null});
  tick(35000);
  assert(cmd("route").length>=3,"failed recovery should retry even with shield-only tray");
  send({routeResult:route});
  assert(!d.querySelector(".ip"));
  assert(!d.querySelector('[data-act="ip"]').disabled);
  w.close();
}
{
  const {w,d,send,tick,cmd}=scenario({auto:true});
  send({routeResult:route});
  send({routeResult:{...route,ip:"192.0.2.16"}});
  tick();
  assert.equal(cmd("test").length,1);
  tick(5000,{online:false});
  assert.equal(cmd("stop").length,1);
  w.close();
}
console.log("PASS offline stop, privacy on path change, route recovery");
