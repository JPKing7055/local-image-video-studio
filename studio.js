'use strict';
const $ = id => document.getElementById(id);
const session = document.querySelector('meta[name=session]').content;
let current = null, busy = false, lastRequest, selection = 0, revision = 0;
const settings = ['resolution','steps','decoder','base','strength','seed'];
const previews = new Map();
let videoMode=false, previousPrivacy=false;
const defaults={steps:20,seed:'',decoder:'full'};
const formState=[{...defaults},{...defaults}];
const isMovie=()=>current?.kind==='videos';

function setMode(video) {
  if(videoMode===video) return;
  for(const key of Object.keys(defaults)) {
    if(!isMovie()) formState[Number(videoMode)][key]=$(key).value;
    $(key).value=formState[Number(video)][key];
  }
  videoMode=video;
  $('retry').hidden=true;
  $('final').value='';
}

function previewCrop() {
  const img=$('picture'), box=$('canvas');
  const w=img.naturalWidth, h=img.naturalHeight;
  $('crop').hidden=!videoMode||!current||isMovie()||!w||!h||w===h;
  if(!$('crop').hidden) {
    const side=Math.min(w,h)*Math.min(box.clientWidth/w,box.clientHeight/h);
    $('crop').style.width=side+'px';
  }
}
$('picture').onload=previewCrop;
window.onresize=previewCrop;

async function api(action, data={}) {
  const res = await fetch('/api/'+action, {
    method:'POST', headers:{'Content-Type':'application/json','X-Studio':session},
    body:JSON.stringify(data), cache:'no-store'
  });
  if(!res.ok) throw new Error((await res.json()).error);
  return action==='image'||action==='thumb' ? res.blob() : res.json();
}
function tell(text='',error=false) {
  $('notice').classList.toggle('error',error);
  $('notice').textContent=text;
}
function report(err) {
  tell(err instanceof TypeError ? '連線中斷，請確認工作室仍在執行。' : err.message,true);
}
function update() {
  const movie=isMovie(), edit=Boolean(current)&&!movie;
  const withSource=movie?Boolean(current.source):edit;
  $('mode').textContent=$('submit').textContent=movie?'調整後重新產生':
    videoMode?(edit?'讓這張圖動起來':'文字生影片'):(edit?'改這張圖':'文字生圖');
  $('prompt').placeholder=videoMode?(withSource?'描述動作與鏡頭，例如蘋果緩緩向右旋轉，鏡頭固定…':'描述主體、場景、動作和鏡頭…'):
    (edit?'描述想修改的地方，例如把蘋果改成綠色…':'描述想要的畫面，例如一顆放在白色桌上的紅蘋果…');
  $('prompt').setAttribute('aria-label',videoMode?'影片描述':'圖片描述');
  $('imageMode').setAttribute('aria-pressed',String(!videoMode));
  $('videoMode').setAttribute('aria-pressed',String(videoMode));
  $('picture').hidden=!edit;
  $('movie').hidden=$('movieTools').hidden=!movie;
  $('back').hidden=!movie||!withSource;
  $('clear').hidden=!current;
  $('clear').textContent=movie?'移除目前影片 ×':'移除目前圖片 ×';
  $('empty').hidden=Boolean(current);
  $('emptyTitle').textContent=videoMode?'想拍什麼？':'想畫什麼？';
  $('emptyText').textContent=videoMode?'描述影片內容，或加入一張圖片作為第一格。':'在下方輸入描述生圖，或拖入、貼上圖片開始修改。';
  $('tag').hidden=!current?.private;
  $('privacy').textContent=$('secret').checked?'私人已開啟':'私人已關閉';
  $('reuse').hidden=movie||!current?.settings;
  $('record').hidden=!current?.settings;
  const s=current?.settings;
  $('description').textContent=s ? [s.final,s.resolution+' 像素 · '+s.steps+' 步 · 種子 '+s.seed,
    (s.decoder==='tiled'?'分塊解碼':'完整解碼')+' · '+(movie?s.frames+' 影格 · 24 FPS':s.base==='qwen21'?'Qwen-Image 2.1':'NQA V1')+(s.lora?' · LoRA 強度 '+s.strength:'')].join('\n') : '';
  $('translateLabel').hidden=videoMode||!edit;
  $('movieSize').hidden=$('duration').hidden=!videoMode;
  for(const id of ['imageSize','modelLabel','loraLabel','strengthLabel']) $(id).hidden=videoMode;
  for (const control of document.querySelectorAll('form input,form textarea,form select,form button,#choose,#clear,#show,#history button,#retry button')) control.disabled=busy;
  $('secret').disabled=busy||movie||Boolean(current?.private);
  $('lora').disabled=busy||!edit||videoMode;
  $('strength').disabled=busy||videoMode||!edit||!$('lora').value;
  $('back').disabled=busy;
  for(const id of ['videoResolution','frames','steps','decoder','seed']) $(id).disabled=busy||movie;
  previewCrop();
  for(const btn of $('history').children) btn.classList.toggle('selected',btn.dataset.id===current?.id);
}
async function select(item) {
  const version=++selection;
  const blob=item ? await api('image',{id:item.id}) : null;
  if(version!==selection) return;
  const movie=item?.kind==='videos';
  for(const media of [$('picture'),$('movie')]) {
    if(media.src) URL.revokeObjectURL(media.src);
    media.removeAttribute('src');
  }
  $('download').removeAttribute('href');
  if(isMovie()) {
    $('secret').checked=previousPrivacy;
    Object.assign(formState[1],defaults);
    for(const key of Object.keys(defaults)) $(key).value=formState[1][key];
    $('videoResolution').value=512;
    $('frames').value=49;
  }
  if(movie) setMode(true);
  if(blob) $(movie?'movie':'picture').src=URL.createObjectURL(blob);
  current=item;
  if(movie) {
    previousPrivacy=$('secret').checked||item.private;
    $('secret').checked=item.private;
    const s=item.settings;
    $('videoResolution').value=s.resolution;
    for(const key of ['steps','decoder','frames']) $(key).value=s[key];
    $('seed').value=s.seed;
    $('download').href=$('movie').src;
    $('download').download=item.id+'.mp4';
    $('movieInfo').textContent=s.resolution+' × '+s.resolution+' · '+s.frames+' 影格 · 24 FPS · 種子 '+s.seed;
  } else if(item?.private) $('secret').checked=true;
  $('prompt').value=$('final').value='';
  if(!movie) $('seed').value='';
  $('retry').hidden=true;
  if(!item) $('lora').value='';
  tell(item?.settings?'種子 '+item.settings.seed+' · '+item.settings.prompt:'');
  update();
}
const observer = new IntersectionObserver(entries=>{
  for(const {target,isIntersecting} of entries) {
    if(!isIntersecting) continue;
    observer.unobserve(target);
    const id=target.parentElement.dataset.id;
    api('thumb',{id}).then(blob=>{
      if(!target.isConnected) return;
      const url=URL.createObjectURL(blob);
      previews.set(id,url);
      target.src=url;
    }).catch(()=>{target.alt='圖片讀取失敗';});
  }
});
async function historyList() {
  const version=++revision;
  const {items}=await api('history',{show:$('show').checked});
  if(version!==revision) return;
  observer.disconnect();
  for(const url of previews.values()) URL.revokeObjectURL(url);
  previews.clear();
  $('history').replaceChildren();
  $('count').textContent=items.length;
  $('none').hidden=items.length>0;
  for(const item of items) {
    const btn=document.createElement('button');
    const img=document.createElement('img');
    btn.dataset.id=item.id;
    btn.onclick=()=>select(item).catch(report);
    img.alt=item.kind==='videos'?'影片':item.kind==='imports'?'匯入原圖':item.source?'改圖':'文字生圖';
    if(item.kind==='videos') btn.classList.add('film');
    btn.title=item.settings?.prompt||img.alt;
    const time=new Date(item.created).toLocaleString('zh-TW',{month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit',hour12:false});
    btn.append(img,(item.private?'私人 · ':'')+time);
    $('history').append(btn);
    observer.observe(img);
  }
  update();
}
async function importFile(file) {
  if(!file||busy) return;
  if(!['image/png','image/jpeg'].includes(file.type)||file.size>11*1024*1024) return tell('請使用 11 MB 以內的 PNG 或 JPEG 圖片。',true);
  busy=true; update(); tell('正在匯入圖片…');
  try {
    const url=await new Promise((resolve,reject)=>{
      const reader=new FileReader();
      reader.onload=()=>resolve(reader.result);
      reader.onerror=()=>reject(new Error('無法讀取圖片。'));
      reader.readAsDataURL(file);
    });
    const prompt=$('prompt').value;
    const item=await api('import',{private:$('secret').checked,ext:file.type==='image/png'?'png':'jpg',data:url.split(',')[1]});
    await select(item);
    $('prompt').value=prompt;
    await historyList();
  } catch(err){ report(err); }
  finally { busy=false; update(); }
}
function request() {
  if(isMovie()) return {revision:current.id,prompt:$('prompt').value.trim(),final:$('final').value.trim()};
  const data={
    source:current?.id||'',private:$('secret').checked,prompt:$('prompt').value.trim(),
    final:$('final').value.trim(),translate:!current||$('translate').checked,lora:Boolean(current&&$('lora').value)
  };
  for(const key of settings) data[key]=['decoder','base'].includes(key)?$(key).value:Number($(key).value);
  if(!$('seed').value) data.seed=null;
  if(videoMode) Object.assign(data,{video:true,frames:Number($('frames').value),
    resolution:Number($('videoResolution').value),translate:true,lora:false,base:'qwen21',strength:1});
  return data;
}
async function track(token) {
  busy=true; update();
  try {
    while(true) {
      const state=await api('progress',{token});
      if(!state.started) { tell(state.busy?'另一個任務正在執行。':'請查看歷史確認結果。'); break; }
      const elapsed=Math.max(0,Math.floor(((state.finished||Date.now())-state.started)/1000));
      const status=state.step+' · '+Math.floor(elapsed/60)+' 分 '+elapsed%60+' 秒';
      tell(status);
      if(!state.busy) {
        sessionStorage.removeItem(session);
        if(state.error) {
          tell(state.error,true);
          $('retry').hidden=!(state.retry&&lastRequest);
        } else if(state.item) {
          await select(state.item);
          await historyList();
          tell(status+' · 種子 '+state.item.settings.seed);
        }
        break;
      }
      await new Promise(resolve=>setTimeout(resolve,800));
    }
  } finally { busy=false; update(); }
}
async function generate(data) {
  if(busy) return;
  if(!data.prompt) return tell('請輸入圖片描述。',true);
  busy=true; update(); $('retry').hidden=true;
  lastRequest=data;
  tell('準備中…');
  try {
    const {token}=await api('start',data);
    sessionStorage.setItem(session,token);
    await track(token);
  } catch(err) { report(err); }
  finally { busy=false; update(); }
}
$('composer').onsubmit=e=>{e.preventDefault(); generate(request());};
$('again').onclick=()=>generate(lastRequest);
$('original').onclick=()=>generate({...lastRequest,translate:false,final:lastRequest.prompt});
$('advanced').onclick=()=>{
  $('options').hidden=!$('options').hidden;
  $('advanced').setAttribute('aria-expanded',String(!$('options').hidden));
  if(!$('options').hidden) $('options').scrollIntoView({block:'nearest'});
};
$('reuse').onclick=async()=>{
  const s=current.settings, hidden=current.private;
  try {
    const source=s.source?(await api('history',{show:hidden})).items.find(i=>i.id===s.source):null;
    if(s.source&&!source) throw new Error('找不到這一版的起始圖。');
    await select(source);
    setMode(false);
    for(const key of settings) $(key).value=s[key];
    $('lora').value=s.lora?'edit':'';
    $('translate').checked=Boolean(s.source && s.translate);
    $('prompt').value=s.prompt;
    $('final').value=s.final;
    update(); $('final').focus();
    tell('已載入這一版。修改最終提示詞即可重送，清空則依預設處理。');
  } catch(err) { report(err); }
};
$('videoMode').onclick=()=>{setMode(true);update();};
$('imageMode').onclick=async()=>{
  if(isMovie()) await select(null);
  setMode(false);update();
};
$('back').onclick=async()=>{
  try {
    const item=(await api('history',{show:current.private})).items.find(i=>i.id===current.source);
    if(!item) throw new Error('找不到起始圖。');
    await select(item);
    setMode(false);update();
  } catch(err){report(err);}
};
$('show').onchange=async()=>{
  try {
    if(!$('show').checked&&current?.private) await select(null);
    await historyList();
  } catch(err) { report(err); }
};
$('clear').onclick=()=>select(null).catch(report);
$('secret').onchange=$('lora').onchange=update;
$('choose').onclick=$('attach').onclick=()=>$('file').click();
$('file').onchange=e=>{ importFile(e.target.files[0]); e.target.value=''; };
document.ondragover=e=>{e.preventDefault();document.body.classList.add('drag');};
document.ondragleave=e=>{if(!e.relatedTarget) document.body.classList.remove('drag');};
document.ondrop=e=>{e.preventDefault();document.body.classList.remove('drag');importFile(e.dataTransfer.files[0]);};
document.onpaste=e=>{
  const file=e.clipboardData.files[0];
  if(file){e.preventDefault();importFile(file);}
};
window.onbeforeunload=e=>{if(busy){e.preventDefault();e.returnValue=true;}};
$('show').checked=$('secret').checked=false;
update();
historyList().catch(report);
const token=sessionStorage.getItem(session);
if(token) track(token).catch(report);
