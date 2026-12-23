'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {test} = require('node:test');

// 直接執行工作室的前端事件處理，只替換瀏覽器與本機 API。
function openStudio(fetch = async()=>({ok:true, json:async()=>({items:[]}), blob:async()=>({})})) {
  const elements = new Map();
  function get(id) {
    if (!elements.has(id)) elements.set(id, {
      checked:true, value:'', children:[], classList:{toggle(){}},
      removeAttribute(key){delete this[key];}, replaceChildren(){}, focus(){}
    });
    return elements.get(id);
  }
  const context = vm.createContext({
    document:{getElementById:get, querySelector:()=>({content:'test'}), querySelectorAll:()=>[]},
    window:{}, sessionStorage:{getItem:()=>null},
    IntersectionObserver:class {disconnect(){}},
    URL:{createObjectURL:()=> 'blob:test', revokeObjectURL(){}},
    fetch
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname,'../studio.js'),'utf8'),context);
  return {get, api:context.api, select:context.select, request:context.request};
}

test('縮圖和原圖以 Blob 讀取，歷史與錯誤仍以 JSON 解析',async()=>{
  const {api}=openStudio(async url=>{
    if(url==='/api/history') return Response.json({items:[]});
    if(url==='/api/missing') return Response.json({error:'找不到圖片'},{status:404});
    return new Response(Uint8Array.of(137,80,78,71),{headers:{'Content-Type':'image/png'}});
  });
  for(const action of ['thumb','image']) {
    const result=await api(action,{id:'demo'});
    assert.ok(result instanceof Blob);
    assert.equal(result.type,'image/png');
    assert.deepEqual(new Uint8Array(await result.arrayBuffer()),Uint8Array.of(137,80,78,71));
  }
  assert.deepEqual(await api('history'),{items:[]});
  await assert.rejects(api('missing'),/找不到圖片/);
});

test('移除圖片及選取一般作品保留私人狀態，重啟後恢復關閉',async()=>{
  const {get,select,request}=openStudio();
  const toggle=get('secret');
  assert.equal(toggle.checked,false);
  const ordinary={id:'a',private:false,settings:{prompt:'測試',final:'test'}};
  await select(ordinary);
  await get('clear').onclick();
  assert.equal(toggle.checked,false);
  toggle.checked=true;
  toggle.onchange();
  await select(ordinary);
  assert.equal(request().private,true);
  await get('reuse').onclick();
  assert.equal(request().private,true);
  await select({id:'b',private:true});
  assert.equal(toggle.disabled,true);
  await get('clear').onclick();
  assert.equal(toggle.disabled,false);
  assert.equal(get('privacy').textContent,'私人已開啟');
  assert.equal(request().source,'');
  assert.equal(request().private,true);
  await select(ordinary);
  assert.equal(request().private,true);
  toggle.checked=false;
  toggle.onchange();
  assert.equal(request().private,false);
  await select({id:'b',private:true});
  assert.equal(request().private,true);
  assert.equal(openStudio().get('secret').checked,false);
});
