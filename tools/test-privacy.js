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
      checked:true, value:'', children:[], options:[], selectedOptions:[], classList:{toggle(){}},setAttribute(key,value){this[key]=value;},
      removeAttribute(key){delete this[key];}, replaceChildren(){this.children=[];}, focus(){}, scrollIntoView(){},
      append(node){this.children.push(node);}, showModal(){this.open=true;}, close(){this.open=false;this.onclose?.();}
    });
    return elements.get(id);
  }
  const context = vm.createContext({
    document:{getElementById:get, querySelector:()=>({content:'test'}), querySelectorAll:()=>[],
      createElement:()=>Object.assign(get(Symbol()),{dataset:{}})},
    window:{}, sessionStorage:{getItem:()=>null,removeItem(){}},
    IntersectionObserver:class {disconnect(){} observe(){}},
    URL:{createObjectURL:()=> 'blob:test', revokeObjectURL(){}},
    fetch
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname,'../studio.js'),'utf8'),context);
  return {get, window:context.window, historyList:context.historyList, track:context.track, api:context.api, select:context.select, request:context.request};
}

test('討論限制輪數，四種整理只填入提示詞，覆蓋前確認，離頁清空',async()=>{
  const sent=[];
  const {get,window,select}=openStudio(async(url,options)=>{
    if(url==='/api/history') return Response.json({items:[]});
    if(url==='/api/image') return new Response('');
    if(url==='/api/discuss') {
      sent.push(JSON.parse(options.body));
      return Response.json({token:'test'});
    }
    if(url==='/api/discuss-progress') return Response.json({busy:false,answer:'result'});
    sent.push(url);
    throw Error(url);
  });
  for(let i=0;i<12;i++){
    get('chatText').value=String(i);
    await get('chatSend').onclick();
  }
  assert.equal(sent.at(-1).turns.length,10);
  assert.equal(sent.at(-1).turns[0].user,'1');
  assert.equal(get('dialogue').children.length,20);
  assert.equal(get('chatTrimmed').hidden,false);
  get('final').value='old';
  window.confirm=()=>false;
  await get('chatCompile').onclick();
  assert.equal(get('final').value,'old');
  window.confirm=()=>true;
  await get('chatCompile').onclick();
  assert.equal(get('final').value,'result');
  assert.equal(get('options').hidden,false);
  await select({id:'a',kind:'images'});
  await get('chatCompile').onclick();
  get('videoMode').onclick();
  await get('chatCompile').onclick();
  await select(null);
  await get('chatCompile').onclick();
  assert.deepEqual(sent.slice(-4).map(x=>x.mode),['image','edit','motion','video']);
  assert.ok(sent.every(x=>typeof x==='object'));
  get('chatClear').onclick();
  assert.equal(get('chatTrimmed').hidden,true);
  for(let i=0;i<3;i++){
    get('chatText').value='a'.repeat(2000);
    await get('chatSend').onclick();
    assert.equal(get('chatTrimmed').hidden,i<2);
  }
  assert.equal(sent.at(-1).turns.length,1);
  window.onpagehide();
  assert.equal(get('dialogue').children.length,0);
  assert.equal(get('chatTrimmed').hidden,true);
});

test('固定設定每次附上、計入總長度，清除對話後保留，離頁清空',async()=>{
  const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
  assert.match(html,/<details id="fixedPanel">/);
  assert.match(html,/id="chatFixed" autocomplete="off" maxlength="1200"/);
  const sent=[];
  const {get,window}=openStudio(async(url,options)=>{
    if(url==='/api/history') return Response.json({items:[]});
    if(url==='/api/discuss') {
      sent.push(JSON.parse(options.body));
      return Response.json({token:'test'});
    }
    return Response.json({busy:false,answer:'r'.repeat(100)});
  });
  const fixed=get('chatFixed');
  fixed.value='p'.repeat(1200);
  fixed.oninput();
  assert.equal(get('fixedCount').textContent,'1200 / 1200 字');
  for(let i=0;i<12;i++) {
    get('chatText').value=String(i);
    await get('chatSend').onclick();
  }
  await get('chatCompile').onclick();
  assert.equal(sent.at(-1).mode,'image');
  assert.equal(sent.at(-1).turns.length,10);
  assert.equal(sent.at(-1).turns[0].user,'2');
  assert.ok(sent.every(x=>x.fixed===fixed.value));
  get('chatClear').onclick();
  assert.equal(fixed.value,'p'.repeat(1200));
  assert.equal(get('chatCompile').disabled,false);
  fixed.value='';
  fixed.oninput();
  for(let i=0;i<2;i++) {
    get('chatText').value='x'.repeat(1600);
    await get('chatSend').onclick();
  }
  fixed.value='q'.repeat(1200);
  fixed.oninput();
  window.confirm=()=>true;
  await get('chatCompile').onclick();
  assert.equal(sent.at(-1).turns.length,1);
  assert.equal(sent.at(-1).fixed,fixed.value);
  assert.equal(get('chatTrimmed').hidden,false);
  get('chatText').value='y'.repeat(1600);
  await get('chatSend').onclick();
  assert.equal(get('dialogue').children.length,2);
  window.onpagehide();
  assert.equal(fixed.value,'');
  assert.equal(get('fixedCount').textContent,'0 / 1200 字');
});

test('中文固定譯文只留在本頁，清對話及切換生圖與文字影片時共用，修改或離頁時失效',async()=>{
  const sent=[];
  const {get,window,select}=openStudio(async(url,options)=>{
    if(url==='/api/history') return Response.json({items:[]});
    if(url==='/api/image') return new Response('');
    if(url==='/api/discuss') {
      sent.push(JSON.parse(options.body));
      return Response.json({token:'test'});
    }
    return Response.json({busy:false,answer:'A woman.',translated:'A woman.'});
  });
  window.confirm=()=>true;
  const fixed=get('chatFixed');
  fixed.value='女性角色';
  fixed.oninput();
  await get('chatCompile').onclick();
  assert.equal(sent.at(-1).translated,undefined);
  get('chatClear').onclick();
  get('videoMode').onclick();
  await get('chatCompile').onclick();
  assert.equal(sent.at(-1).translated,'A woman.');
  await select({id:'a',kind:'images'});
  await get('chatCompile').onclick();
  assert.equal(sent.at(-1).translated,undefined);
  await select(null);
  fixed.value='女性角色，短髮';
  fixed.oninput();
  await get('chatCompile').onclick();
  assert.equal(sent.at(-1).translated,undefined);
  window.onpagehide();
  fixed.value='女性角色，短髮';
  await get('chatCompile').onclick();
  assert.equal(sent.at(-1).translated,undefined);
});

test('長英文提示詞完整填入，超限提醒且原內容不變',async()=>{
  const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
  assert.match(html,/id="chatTrimmed"[^>]*hidden>較早的內容已不再參考，重要設定請重新說明</);
  assert.match(html,/id="chatText"[^>]*maxlength="2000"/);
  const long='A softly lit scene. '.repeat(90).trim();
  let reply={answer:'ok'};
  const {get}=openStudio(async url=>{
    if(url==='/api/history') return Response.json({items:[]});
    if(url==='/api/discuss') return Response.json({token:'test'});
    assert.equal(url,'/api/discuss-progress');
    return Response.json({busy:false,...reply});
  });
  const field=get('chatText');
  field.maxLength=2000;
  field.selectionStart=field.selectionEnd=0;
  let blocked=false;
  field.onbeforeinput({data:'a'.repeat(2001),preventDefault(){blocked=true;}});
  assert.equal(blocked,true);
  assert.match(get('chatStatus').textContent,/2000/);
  field.value='a'.repeat(2000);
  await get('chatSend').onclick();
  reply={answer:long};
  await get('chatCompile').onclick();
  assert.ok(long.length>1500);
  assert.equal(get('final').value,long);
  assert.equal(get('options').hidden,false);
  reply={error:'整理結果超過 3000 字元，請縮短討論內容後再試。'};
  await get('chatCompile').onclick();
  assert.match(get('chatStatus').textContent,/3000/);
  assert.equal(get('final').value,long);
});

test('管理只全選可見作品，取消不移除，確認後重整清單',async()=>{
  const calls=[];
  let items=[{id:'a',private:false},{id:'b',private:true}];
  const {get,historyList}=openStudio(async(url,options)=>{
    const body=JSON.parse(options.body);
    if(url==='/api/history') return Response.json({items:items.filter(i=>body.show||!i.private)});
    calls.push([url,body]);
    if(url==='/api/remove-preview') return Response.json({count:1,token:'test',affected:1,movies:[]});
    items=items.filter(i=>i.id!=='a');
    return Response.json({count:1});
  });
  get('show').checked=true;
  await historyList();
  get('manage').onclick();
  function all(){get('allWorks').checked=true;get('allWorks').onchange();}
  all();
  assert.equal(get('checkedCount').textContent,'已選 2 件');
  get('show').checked=false;
  await get('show').onchange();
  assert.equal(get('removeFiles').disabled,true);
  all();
  await get('removeOnly').onclick();
  assert.equal(get('confirmRemoval').open,true);
  assert.match(get('dependencies').textContent,/無法回到起始圖/);
  get('cancelRemoval').onclick();
  assert.deepEqual(calls,[['/api/remove-preview',{mode:'history',ids:['a'],show:false}]]);
  await get('removeFiles').onclick();
  assert.match(get('removalTitle').textContent,/連同檔案刪除 · 1 件/);
  await get('acceptRemoval').onclick();
  assert.deepEqual(calls.slice(1),[['/api/remove-preview',{mode:'files',ids:['a'],show:false}],
    ['/api/remove-confirm',{token:'test',show:false}]]);
  assert.equal(get('history').children.length,0);
  assert.equal(get('manage').disabled,false);
  assert.equal(get('removeOnly').disabled,true);
});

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
  const ordinary={id:'a',private:false,settings:{prompt:'測試',final:'test',source:'',translate:true}};
  await select(ordinary);
  await get('clear').onclick();
  assert.equal(toggle.checked,false);
  toggle.checked=true;
  toggle.onchange();
  await select(ordinary);
  assert.equal(request().private,true);
  await get('reuse').onclick();
  assert.equal(get('translate').checked,false);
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
test('四種生成動作、置中裁切預覽及影片重做',async()=>{
  const source={id:'photo',kind:'images',private:false};
  const {get,select,request}=openStudio(async()=>({ok:true,json:async()=>({items:[source]}),blob:async()=>({})}));
  assert.equal(get('submit').textContent,'文字生圖');
  get('videoMode').onclick();
  assert.equal(get('submit').textContent,'文字生影片');
  await select(source);
  assert.equal(get('submit').textContent,'讓這張圖動起來');
  Object.assign(get('picture'),{naturalWidth:800,naturalHeight:600});
  Object.assign(get('canvas'),{clientWidth:500,clientHeight:500});
  get('crop').style={};
  get('picture').onload();
  assert.equal(get('crop').hidden,true);
  get('picture').naturalWidth=1500;
  get('picture').onload();
  assert.equal(get('crop').style.width,'400px');
  assert.equal(get('crop').style.height,'200px');
  assert.equal(get('crop').hidden,false);
  get('frames').value='49';
  get('videoResolution').value='480';
  assert.equal(request().frames,49);
  assert.equal(request().steps,4);
  assert.equal(request().translate,true);
  get('motionEnglish').checked=false;
  assert.equal(request().translate,false);
  const clip={id:'clip',kind:'videos',private:true,source:'photo',settings:{prompt:'杯子保持不動',final:'The cup remains still.',seed:123,decoder:'full',frames:49,resolution:512,steps:20}};
  await select(clip);
  assert.equal(get('movie').hidden,false);
  assert.match(get('movieInfo').textContent,/舊模型/);
  assert.equal(get('videoResolution').value,480);
  assert.equal(get('submit').textContent,'調整後重新產生');
  assert.equal(get('seed').disabled,true);
  assert.equal(get('secret').checked,true);
  assert.equal(request().revision,'clip');
  assert.equal(request().newSeed,false);
  get('seedChoice').value='new';
  get('usePrompt').onclick();
  assert.equal(get('sentText').textContent,clip.settings.final);
  assert.equal(get('options').hidden,false);
  assert.equal(request().prompt,clip.settings.prompt);
  assert.equal(request().final,clip.settings.final);
  get('final').value='The cup stays still.';
  assert.equal(request().final,'The cup stays still.');
  assert.equal(request().newSeed,true);
  assert.equal(get('sentText').textContent,clip.settings.final);
  assert.equal(get('download').download,'clip.mp4');
  await get('back').onclick();
  assert.equal(get('submit').textContent,'改這張圖');
  assert.equal(request().source,'photo');
  assert.equal(get('secret').checked,true);
  await select({...clip,model:'wan22-i2v-14b',width:624,height:368,settings:{...clip.settings,steps:4,resolution:480}});
  assert.equal(request().newSeed,false);
  assert.match(get('movieInfo').textContent,/624 × 368 · 49 影格 · 16 FPS/);
  assert.equal(request().translate,false);
  await select({...clip, source:'',private:false});
  assert.equal(get('back').hidden,true);
  assert.equal(get('secret').checked,false);
  await get('clear').onclick();
  assert.equal(get('secret').checked,true);
});

test('載入改圖作品會還原英文整理選項',async()=>{
  const {get,select}=openStudio(async()=>({ok:true,json:async()=>({items:[{id:'source'}]}),blob:async()=>({})}));
  for(const translate of [false,true]) {
    await select({id:'edit',settings:{source:'source',translate,prompt:'改成藍色',final:'blue'}});
    await get('reuse').onclick();
    assert.equal(get('translate').checked,translate);
  }
});

test('自動接力失敗後可直接以私人第一格重做影片',async()=>{
  const firstItem={id:'still',kind:'images',private:true,settings:{seed:123,prompt:'測試'}};
  const {get,track,request}=openStudio(async url=>({
    ok:true,blob:async()=>({}),
    json:async()=>url.endsWith('/progress')
      ?{firstItem,busy:false,started:1,finished:2,error:'影片失敗',motion:'Pan right.'}
      :{items:[]}
  }));
  await track('mock');
  assert.match(get('notice').textContent,/第一格已保留/);
  assert.equal(get('submit').textContent,'讓這張圖動起來');
  assert.equal(request().source,'still');
  assert.equal(request().seed,123);
  assert.equal(request().private,true);
  assert.equal(request().prompt,'Pan right.');
  assert.equal(request().translate,false);
});

test('640 尺寸切換至支援的 33 影格',()=>{
  const {get}=openStudio();
  const options=[{value:'33'},{value:'49'},{value:'81'}];
  Object.assign(get('frames'),{options,selectedOptions:[options[1]],value:'49'});
  get('videoResolution').value='640';
  get('videoResolution').onchange();
  assert.equal(get('frames').value,'33');
  assert.equal(options[1].disabled,true);
  get('videoResolution').value='480';
  get('videoResolution').onchange();
  assert.equal(options[1].disabled,false);
  assert.equal(options[2].disabled,false);
  get('videoResolution').value='384';
  get('videoResolution').onchange();
  assert.equal(options[2].disabled,true);
});
