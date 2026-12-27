const {JSDOM}=require("jsdom"), fs=require('fs'),assert=require('assert');
const requests=[];
const {window:w}=new JSDOM(fs.readFileSync('windows/ui/index.html','utf8'),{runScripts:"outside-only"});
w.ipc={postMessage:msg=>requests.push(JSON.parse(msg))};
w.eval(fs.readFileSync('windows/ui/app.js','utf8'));
w.receive({ready:true,smoke:true});
console.log(requests.map(r=>r.cmd));assert(requests.at(-1).ok);
