'use strict';
const $ = id => document.getElementById(id);
const session = document.querySelector('meta[name=session]').content;
let current = null, busy = false, lastRequest, selection = 0, revision = 0;
const settings = ['resolution','steps','decoder','base','strength','seed'];
const previews = new Map();
const checkedWorks=new Set();
let managing=false, removal=null;
let turns=[], discussionJob=null;
let videoMode=false, previousPrivacy=false;
const defaults={steps:20,seed:'',decoder:'full'};
const formState=[{...defaults},{...defaults}];
const isMovie=()=>current?.kind==='videos';

const legacy=item=>item?.kind==='videos' && item.model!=='wan22-i2v-14b';
function movieSummary(item) {
  const s=item.settings;
  const size=(item.width||s.resolution)+' × '+(item.height||s.resolution);
  return (legacy(item)?'舊模型':'Wan 14B Turbo')+' · '+size+' · '+s.frames+' 影格 · '+(legacy(item)?24:16)+' FPS';
}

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
  $('crop').hidden=!videoMode||!current||isMovie()||!w||!h||(w<=2*h&&h<=2*w);
  if(!$('crop').hidden) {
    const scale=Math.min(box.clientWidth/w,box.clientHeight/h);
    $('crop').style.width=Math.min(w,2*h)*scale+'px';
    $('crop').style.height=Math.min(h,2*w)*scale+'px';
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
function syncVideoOptions() {
  const size=Number($('videoResolution').value);
  const frames=$('frames');
  for(const option of frames.options) {
    option.disabled=(size===640 && option.value!=='33') || (option.value==='81' && size!==480);
  }
  if(frames.selectedOptions[0]?.disabled) frames.value='33';
}
$('videoResolution').onchange=syncVideoOptions;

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
  $('emptyText').textContent=videoMode?'輸入描述後會先生成第一格並存入歷史，再讓它動起來。也可直接加入圖片。':'在下方輸入描述生圖，或拖入、貼上圖片開始修改。';
  $('tag').hidden=!current?.private;
  $('privacy').textContent=$('secret').checked?'私人已開啟':'私人已關閉';
  $('reuse').hidden=movie||!current?.settings;
  $('record').hidden=!current?.settings;
  const s=current?.settings;
  $('description').textContent=s ? [s.final,(movie?'':s.resolution+' 像素 · ')+s.steps+' 步 · 種子 '+s.seed,
    (s.decoder==='tiled'?'分塊解碼':'完整解碼')+' · '+(movie?movieSummary(current):s.base==='qwen21'?'Qwen-Image 2.1':'NQA V1')+(s.lora?' · LoRA 強度 '+s.strength:'')].join('\n') : '';
  $('translateLabel').hidden=videoMode||!edit;
  $('stepsLabel').hidden=videoMode;
  $('turbo').hidden=!videoMode;
  $('motionLabel').hidden=!videoMode||!withSource;
  $('movieSize').hidden=$('duration').hidden=!videoMode;
  for(const id of ['imageSize','modelLabel','loraLabel','strengthLabel']) $(id).hidden=videoMode;
  for (const control of document.querySelectorAll('form input,form textarea,form select,form button,#choose,#clear,#show,#history button,#retry button')) control.disabled=busy;
  $('secret').disabled=busy||movie||Boolean(current?.private);
  $('lora').disabled=busy||!edit||videoMode;
  $('strength').disabled=busy||videoMode||!edit||!$('lora').value;
  $('back').disabled=$('seedChoice').disabled=$('usePrompt').disabled=busy;
  for(const id of ['videoResolution','frames','steps','decoder','seed']) $(id).disabled=busy||movie;
  $('steps').disabled=busy||videoMode;
  $('chatFixed').disabled=$('chatText').disabled=$('chatSend').disabled=$('chatClear').disabled=busy;
  updateFixed();
  $('chatStop').disabled=!discussionJob||discussionJob.stopping;
  $('discuss').disabled=busy&&!discussionJob;
  if(videoMode) syncVideoOptions();
  previewCrop();
  updateManagement();
}

function updateFixed() {
  const fixed=$('chatFixed').value;
  $('fixedCount').textContent=fixed.length+' / 1200 字';
  $('chatCompile').disabled=busy||(!turns.length&&!fixed.trim());
}
let fixedTranslation=null;
$('chatFixed').oninput=()=>{fixedTranslation=null;updateFixed();};
function showChatStatus(text,error=false) {
  $('chatStatus').textContent=text;
  $('chatStatus').classList.toggle('error',error);
}
function renderTurns(pending='') {
  const log=$('dialogue');
  log.replaceChildren();
  function line(text,mine) {
    const p=document.createElement('p');
    p.classList.toggle('mine',mine);
    p.textContent=(mine?'我　':'助手　')+text;
    log.append(p);
  }
  for(const turn of turns) { line(turn.user,true); line(turn.reply,false); }
  if(pending) line(pending,true);
  log.scrollTop=log.scrollHeight;
}
function recentTurns(all,reserve=0) {
  const kept=all.slice(-10);
  let size=kept.reduce((n,t)=>n+t.user.length+t.reply.length,reserve);
  while(kept.length && size>4500) {
    const old=kept.shift();
    size-=old.user.length+old.reply.length;
  }
  return kept;
}
function discussionMode() {
  const source=isMovie()?current.source:current;
  return videoMode?(source?'motion':'video'):(source?'edit':'image');
}
async function discuss(compile) {
  if(busy) return;
  const text=$('chatText').value.trim();
  const fixed=$('chatFixed').value;
  if(fixed.length>1200) return showChatStatus('固定設定最多 1200 字，請縮短後再試。',true);
  if(text.length>2000) return showChatStatus('每則訊息限 2000 字，請縮短後再送出。',true);
  if(compile && text) return showChatStatus('請先送出或清空尚未送出的訊息。',true);
  if(compile?(!turns.length&&!fixed.trim()):!text) return showChatStatus('請先輸入討論內容。',true);
  const mode=compile?discussionMode():'chat';
  const context=recentTurns(turns,fixed.length+text.length);
  const job=discussionJob={};
  busy=true;
  update();
  renderTurns(text);
  showChatStatus('準備中…');
  try {
    const split=mode==='image'||mode==='video';
    const translated=split&&fixedTranslation?.fixed===fixed?fixedTranslation.text:undefined;
    const start=await api('discuss',{text,mode,fixed,turns:context,translated});
    job.token=start.token;
    if(job.stopping) await stopDiscussion(job);
    while(discussionJob===job) {
      const state=await api('discuss-progress',{token:job.token});
      if(discussionJob!==job) return;
      if(!state.busy) {
        if(job.stopping) return showChatStatus('已停止討論。');
        if(split&&state.translated&&fixed===$('chatFixed').value) fixedTranslation={fixed,text:state.translated};
        if(state.error) throw new Error(state.error);
        if(!state.answer) throw new Error('沒有收到回覆，請再試一次。');
        if(compile) {
          if(context.length<turns.length) $('chatTrimmed').hidden=false;
          turns=context;
          if($('final').value.trim()&&!window.confirm('最終提示詞已有內容，要覆蓋嗎？')) {
            return showChatStatus('已保留原本的最終提示詞。');
          }
          $('final').value=state.answer;
          $('options').hidden=false;
          $('advanced').setAttribute('aria-expanded','true');
          showChatStatus('已填入最終提示詞，請確認後再手動生成。');
        } else {
          const next=recentTurns([...context,{user:text,reply:state.answer}],fixed.length);
          if(next.length<turns.length+1) $('chatTrimmed').hidden=false;
          turns=next;
          $('chatText').value='';
          showChatStatus('');
        }
        break;
      }
      if(!job.stopping) showChatStatus(state.step+'…');
      await new Promise(resolve=>setTimeout(resolve,400));
    }
  } catch(err) {
    showChatStatus(err instanceof TypeError?'工作室連線中斷，請確認本機服務。':err.message,true);
  } finally {
    if(discussionJob===job) {
      discussionJob=null;
      busy=false; renderTurns(); update();
      if(compile&&!$('options').hidden) { $('final').focus(); $('final').scrollIntoView({block:'nearest'}); }
      else $('chatText').focus();
    }
  }
}
async function stopDiscussion(job) {
  job.stopping=true;
  $('chatStop').disabled=true;
  showChatStatus('正在停止討論…');
  if(job.token) {
    try { await api('discuss-stop',{token:job.token}); }
    catch { if(discussionJob===job) showChatStatus('停止請求未確認，正在查詢狀態。',true); }
  }
}
$('discuss').onclick=()=>{
  $('discussion').hidden=!$('discussion').hidden;
  $('discuss').setAttribute('aria-expanded',String(!$('discussion').hidden));
  if(!$('discussion').hidden) $('chatText').focus();
};
$('chatSend').onclick=()=>discuss(false);
function limitDiscussionInput(field,e) {
  if(e.data && field.value.length+e.data.length-(field.selectionEnd-field.selectionStart)>field.maxLength) {
    e.preventDefault();
    showChatStatus(field===$('chatFixed')?'固定設定最多 1200 字，請縮短後再輸入。':'每則訊息限 2000 字，請縮短後再輸入。',true);
  }
}
$('chatText').onbeforeinput=e=>limitDiscussionInput($('chatText'),e);
$('chatFixed').onbeforeinput=e=>limitDiscussionInput($('chatFixed'),e);
$('chatCompile').onclick=()=>discuss(true);
$('chatStop').onclick=()=>stopDiscussion(discussionJob);
$('chatClear').onclick=()=>{
  $('chatTrimmed').hidden=true;
  turns=[]; $('chatText').value=''; renderTurns(); showChatStatus('已清除對話。'); update();
};
window.onpagehide=()=>{
  fixedTranslation=null;
  $('chatFixed').value='';
  $('fixedPanel').open=false;
  $('chatTrimmed').hidden=true;
  if(discussionJob?.token) fetch('/api/discuss-stop',{method:'POST',keepalive:true,
    headers:{'Content-Type':'application/json','X-Studio':session},body:JSON.stringify({token:discussionJob.token})}).catch(()=>{});
  if(discussionJob) { discussionJob=null; busy=false; }
  turns=[]; $('chatText').value=''; renderTurns(); showChatStatus(''); update();
};

function updateManagement() {
  const cards=$('history').children;
  $('manage').disabled=busy;
  $('manage').textContent=managing?'完成':'管理';
  $('manage').setAttribute('aria-pressed',String(managing));
  $('management').hidden=!managing;
  $('checkedCount').textContent='已選 '+checkedWorks.size+' 件';
  $('allWorks').disabled=busy||!cards.length;
  $('allWorks').checked=!!cards.length&&checkedWorks.size===cards.length;
  $('allWorks').indeterminate=!!checkedWorks.size&&!$('allWorks').checked;
  $('removeOnly').disabled=$('removeFiles').disabled=busy||!checkedWorks.size;
  for(const btn of cards) {
    btn.classList.toggle('selected',!managing&&btn.dataset.id===current?.id);
    if(managing) {
      btn.setAttribute('role','checkbox');
      btn.setAttribute('aria-checked',String(checkedWorks.has(btn.dataset.id)));
    } else {
      btn.removeAttribute('role');
      btn.removeAttribute('aria-checked');
    }
  }
}
function managementMessage(text='',error=false) {
  $('manageNotice').textContent=text;
  $('manageNotice').classList.toggle('error',error);
}
$('manage').onclick=()=>{
  if(busy) return;
  managing=!managing;
  checkedWorks.clear();
  managementMessage();
  updateManagement();
};
$('allWorks').onchange=()=>{
  checkedWorks.clear();
  if($('allWorks').checked) for(const btn of $('history').children) checkedWorks.add(btn.dataset.id);
  updateManagement();
};
async function previewRemoval(mode) {
  if(busy||!managing||!checkedWorks.size) return;
  busy=true;
  managementMessage();
  update();
  try {
    const show=$('show').checked;
    const plan=await api('remove-preview',{mode,show,ids:[...checkedWorks]});
    const files=mode==='files';
    $('removalTitle').textContent=(files?'連同檔案刪除':'只從歷史移除')+' · '+plan.count+' 件';
    $('removalInfo').textContent=files
      ?'所選作品的圖片、匯入副本或影片，連同歷史紀錄和影片縮圖，都會移到 Windows 資源回收筒。匯入前的原檔不受影響。'
      :'只將歷史紀錄和影片縮圖移到 Windows 資源回收筒。圖片、匯入副本和影片仍留在作品資料夾。';
    const movies=plan.movies.map(m=>new Date(m.created).toLocaleString('zh-TW')+' · '+m.id.slice(-6));
    if(plan.affected>movies.length) movies.push('另有未顯示的私人影片');
    $('dependencies').textContent=plan.affected
      ?'選取的圖片是其他 '+plan.affected+' 支影片的起始圖。移除後，這些影片將無法回到起始圖或重新產生。\n'+movies.join('\n'):'';
    removal={token:plan.token,show};
    $('confirmRemoval').showModal();
  } catch(err) {
    busy=false;
    removal=null;
    managementMessage(err.message,true);
    update();
  }
}
$('removeOnly').onclick=()=>previewRemoval('history');
$('removeFiles').onclick=()=>previewRemoval('files');
$('cancelRemoval').onclick=()=>$('confirmRemoval').close();
$('confirmRemoval').onclose=()=>{
  if(removal) {
    removal=null;
    busy=false;
    update();
  }
};
$('acceptRemoval').onclick=async()=>{
  if(!removal) return;
  const confirmation=removal;
  removal=null;
  $('confirmRemoval').close();
  const removedCurrent=checkedWorks.has(current?.id);
  let result, failure;
  try {
    result=await api('remove-confirm',confirmation);
  } catch(err) { failure=err; }
  try {
    await historyList();
    if(removedCurrent && ![...$('history').children].some(btn=>btn.dataset.id===current?.id)) await select(null);
    if(failure) managementMessage(failure.message,true);
    else managementMessage('已移除 '+result.count+' 件作品的歷史紀錄。');
  } catch(err) { managementMessage(failure?.message||err.message,true); }
  finally { busy=false; update(); }
};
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
    $('videoResolution').value=480;
    $('frames').value=33;
  }
  if(movie) setMode(true);
  if(blob) $(movie?'movie':'picture').src=URL.createObjectURL(blob);
  current=item;
  $('sentText').textContent=movie?item.settings.final:'';
  if(movie) {
    previousPrivacy=$('secret').checked||item.private;
    $('secret').checked=item.private;
    const s=item.settings;
    $('videoResolution').value=legacy(item)?480:s.resolution;
    $('frames').value=legacy(item)?33:s.frames;
    $('decoder').value=legacy(item)?'full':s.decoder;
    $('seed').value=s.seed;
    $('seedChoice').value='keep';
    $('download').href=$('movie').src;
    $('download').download=item.id+'.mp4';
    $('movieInfo').textContent=movieSummary(item)+' · 種子 '+s.seed+(legacy(item)?' · 重做改用 14B'+(item.source?'':' 自動接力'):'');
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
  checkedWorks.clear();
  $('history').replaceChildren();
  $('count').textContent=items.length;
  $('none').hidden=items.length>0;
  for(const item of items) {
    const btn=document.createElement('button');
    const img=document.createElement('img');
    btn.dataset.id=item.id;
    btn.onclick=()=>{
      if(!managing) return select(item).catch(report);
      if(busy||item.private&&!$('show').checked) return;
      if(checkedWorks.has(item.id)) checkedWorks.delete(item.id);
      else checkedWorks.add(item.id);
      updateManagement();
    };
    img.alt=item.kind==='videos'?'影片':item.kind==='imports'?'匯入原圖':item.source?'改圖':'文字生圖';
    if(item.kind==='videos') btn.classList.add('film');
    if(legacy(item)) btn.classList.add('legacy');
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
  if(isMovie()) return {revision:current.id,newSeed:$('seedChoice').value==='new',translate:$('motionEnglish').checked,prompt:$('prompt').value.trim(),final:$('final').value.trim()};
  const data={
    source:current?.id||'',private:$('secret').checked,prompt:$('prompt').value.trim(),
    final:$('final').value.trim(),translate:!current||$('translate').checked,lora:Boolean(current&&$('lora').value)
  };
  for(const key of settings) data[key]=['decoder','base'].includes(key)?$(key).value:Number($(key).value);
  if(!$('seed').value) data.seed=null;
  if(videoMode) Object.assign(data,{video:true,frames:Number($('frames').value),
    resolution:Number($('videoResolution').value),steps:4,translate:!current||$('motionEnglish').checked,lora:false,base:'qwen21',strength:1});
  return data;
}
async function track(token) {
  busy=true; update();
  try {
    while(true) {
      const state=await api('progress',{token});
      if(!state.started) { tell(state.busy?'另一個任務正在執行。':'請查看歷史確認結果。'); break; }
      const elapsed=Math.max(0,Math.floor(((state.finished||Date.now())-state.started)/1000));
      const status=(state.phase?state.phase+' · ':'')+state.step+' · '+Math.floor(elapsed/60)+' 分 '+elapsed%60+' 秒';
      tell(status);
      if(!state.busy) {
        sessionStorage.removeItem(session);
        if(state.error) {
          if(state.firstItem) {
            await select(state.firstItem);
            setMode(true);
            $('seed').value=state.firstItem.settings.seed;
            $('prompt').value=state.motion;
            $('motionEnglish').checked=false;
            await historyList();
          }
          tell((state.firstItem?'第一格已保留，可直接重做影片。':'')+state.error,true);
          $('original').hidden=Boolean(lastRequest?.video&&!lastRequest.source || lastRequest?.revision&&!current?.source);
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
  if(!data.prompt) data.prompt=data.final;
  if(!data.prompt) return tell(videoMode?'請輸入影片描述。':'請輸入圖片描述。',true);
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
$('usePrompt').onclick=()=>{
  if(!isMovie()||busy) return;
  if(!$('prompt').value.trim()) $('prompt').value=current.settings.prompt;
  $('final').value=current.settings.final;
  $('options').hidden=false;
  $('advanced').setAttribute('aria-expanded','true');
  $('final').focus();
  $('final').scrollIntoView({block:'nearest'});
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
  checkedWorks.clear();
  managementMessage();
  $('history').replaceChildren();
  updateManagement();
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
window.onbeforeunload=e=>{if(busy&&!discussionJob){e.preventDefault();e.returnValue=true;}};
$('motionEnglish').checked=true;
$('show').checked=$('secret').checked=false;
update();
historyList().catch(report);
const token=sessionStorage.getItem(session);
if(token) track(token).catch(report);
