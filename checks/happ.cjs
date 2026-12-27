const {JSDOM}=require("jsdom"),fs=require("node:fs"),assert=require("node:assert/strict");
const html=fs.readFileSync("windows/ui/index.html","utf8")
  .replace("/*STYLE*/",()=>fs.readFileSync("windows/ui/style.css","utf8"))
  .replace("/*SCRIPT*/",()=>fs.readFileSync("windows/ui/app.js","utf8"))
  .replaceAll("@HAPPICON@",fs.readFileSync("macos/Happ.png").toString("base64"));
for (const zapret of [false,true]){
 const events=[];
 const {window:w}=new JSDOM(html,{runScripts:"dangerously",beforeParse(win){win.ipc={postMessage:s=>events.push(JSON.parse(s))}}});
 const d=w.document;
 const send=v=>w.receive(v);
 const click=id=>d.querySelector('[data-act="'+id+'"]').click();
 const check=(selector)=>{const item=d.querySelector(selector);assert(item,selector);assert(item.getAttribute("style").includes('var(--happ)'),item.outerHTML);assert.equal(item.textContent,"")};
 const route={ip:'192.0.2.1',country:'CH',client:'Happ',node:'ZRH',warp:false,zapret};
 const reading={country:'CH',client:'Happ',node:'ZRH',date:Date.now(),mode:'Полный',source:'Cloudflare',ping:37,jitter:7,down:11.4,up:1.7,verified:true,complete:true,zapret};
 send({ready:true,version:"2.2.1-test.1",saved:{}});send({routeResult:route});
 assert(d.querySelector("header").textContent.includes("Тест"));
 check("main .logo");click('test');send({stage:'Загрузка',sample:13,progress:.3});check('main .logo');
 send({finished:true,reading,route});check('.history .logo');
 click("page1");check("section .logo");check(".history .logo");
 assert(d.body.textContent.includes(zapret?'Happ + Zapret':'Happ'));
 click('widget');check('header .logo');check('.history .logo');
 send({click:'test'});check('.speed .logo');send({finished:true,reading,route});check('.speed .logo');
 console.log('PASS: Happ'+(zapret?' + Zapret':'')+' in active test, history, ranking, compact view and final tray result');
 w.close();
}
