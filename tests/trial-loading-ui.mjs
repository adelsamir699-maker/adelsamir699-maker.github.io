import {JSDOM} from 'jsdom';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=name=>readFileSync(new URL('../'+name,import.meta.url),'utf8');
const tick=()=>new Promise(r=>setImmediate(r));
async function run(result) {
  let resolve;
  const pending = new Promise(r=>{resolve=r});
  const d=new JSDOM(read('register.html'),{url:'https://example.test/register.html?t=fixture',runScripts:'outside-only'});
  const w=d.window, $=id=>w.document.getElementById(id);
  assert.equal($('verifyWrap').hidden,false);
  assert.equal($('formWrap').hidden,true);
  w.MIZAN_CONFIG={};w.supabase={createClient:()=>({rpc:()=>pending})};
  w.eval(read('register.js')); await tick();
  assert.match($('verifyMsg').textContent,/بنتأكد/);
  assert.equal($('formWrap').hidden,true);
  resolve(result);await tick();
  const state={form:!$('formWrap').hidden,closed:!$('closedWrap').hidden,retry:!$('verifyRetry').hidden,message:$('verifyMsg').textContent};
  d.window.close();return state;
}
assert.equal((await run({data:{ok:true}})).form,true);
assert.equal((await run({data:{ok:false,reason:'closed'}})).closed,true);
let invalid=await run({data:{ok:false,reason:'token'}});assert.equal(invalid.form,false);assert.match(invalid.message,/مش صالح/);
let unavailable=await run({error:{code:'runtime'}});assert.equal(unavailable.retry,true);assert.equal(unavailable.form,false);
console.log('Registration paints before verification; form, closed, invalid-link and retry states pass.');
