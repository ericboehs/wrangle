// Vendored from browser-use/jev-ultrafast (MIT, Copyright (c) 2026 Browser Use).
// Modified: the page cache global was renamed from __jevFast to __wrangle; the walk now enters open
// shadow roots and same-origin frames; key, hover, and dialog candidates are offered; and the
// geometry and hit-testing helpers the page function needs live on the cache.
(() => {
  if (!document.body) return null;
  const cache = window.__wrangle ||= {ids:new WeakMap(), nodes:new Map(), next:1};
  const identity = e => {
    if (!cache.ids.has(e)) cache.ids.set(e,cache.next++);
    const id=cache.ids.get(e); cache.nodes.set(id,e); return id;
  };
  for (const [id,e] of cache.nodes) if (!e.isConnected) cache.nodes.delete(id);
  const safe = e => !['password','file','hidden'].includes(e.type);
  // The parent of a node, stepping out of a shadow root into its host. Frames are a boundary: an
  // element inside one never claims an ancestor in the document that holds it.
  const up = n => n.parentNode?.nodeType===11 && n.parentNode.host ? n.parentNode.host : n.parentElement;
  const hidden = e => { for (let n=e; n; n=up(n)) if (n.matches?.('[aria-hidden="true"],[inert]')) return true; return false; };
  // A styled checkbox or radio is often a transparent native input over a drawn box. It still takes the
  // press, so its own opacity doesn't hide it; anything around it that is transparent still does.
  const drawnOver = e => e.tagName==='INPUT' && ['checkbox','radio'].includes(e.type) &&
    e.checkVisibility({checkVisibilityCSS:true}) && !!up(e) && visible(up(e));
  const visible = e => !hidden(e) &&
    (e.checkVisibility({checkOpacity:true,checkVisibilityCSS:true}) || drawnOver(e));
  const frameTags = ['IFRAME','FRAME'];
  // Where a frame's document starts, in the coordinates of the window that holds the frame.
  const frameOrigin = f => {
    const r=f.getBoundingClientRect(), cs=f.ownerDocument.defaultView.getComputedStyle(f);
    return {x:r.x+f.clientLeft+parseFloat(cs.paddingLeft||0), y:r.y+f.clientTop+parseFloat(cs.paddingTop||0),
      w:f.clientWidth-parseFloat(cs.paddingLeft||0)-parseFloat(cs.paddingRight||0),
      h:f.clientHeight-parseFloat(cs.paddingTop||0)-parseFloat(cs.paddingBottom||0)};
  };
  const frameDocument = f => { try { return f.contentDocument?.body ? f.contentDocument : null; } catch (_) { return null; } };
  // An element's rectangle in the top window's viewport, or null if a frame between them is gone.
  cache.rectOf = e => {
    const r=e.getBoundingClientRect(); let x=r.x, y=r.y, w=e.ownerDocument.defaultView;
    while (w && w!==window) {
      let f=null; try { f=w.frameElement; } catch (_) { return null; }
      if (!f) return null;
      const o=frameOrigin(f); x+=o.x; y+=o.y; w=f.ownerDocument.defaultView;
    }
    return {x,y,width:r.width,height:r.height};
  };
  // The element a pointer at top-viewport (x, y) would reach, through open shadow roots and
  // same-origin frames. A closed shadow root or a foreign frame stops the descent at its host.
  cache.hit = (x,y) => {
    let doc=document, dx=0, dy=0, found=null;
    for (let depth=0; depth<16; depth++) {
      let h=doc.elementFromPoint(x-dx,y-dy);
      if (!h) return found;
      for (let i=0; i<16 && h.shadowRoot; i++) {
        const inner=h.shadowRoot.elementFromPoint(x-dx,y-dy);
        if (!inner || inner===h) break;
        h=inner;
      }
      found=h;
      const inner=frameTags.includes(h.tagName) && frameDocument(h);
      if (!inner) return found;
      const o=frameOrigin(h); dx+=o.x; dy+=o.y; doc=inner;
    }
    return found;
  };
  // Whether `hit` is `target` or inside it, crossing shadow boundaries but never a frame.
  cache.within = (target,hit) => { for (let n=hit; n; n=n.parentNode||n.host) if (n===target) return true; return false; };
  cache.visible = visible;
  const name = (e,seen=new Set()) => {
    if (!e || seen.has(e)) return '';
    seen.add(e);
    const root=e.getRootNode();
    const referenced=(e.getAttribute('aria-labelledby')||'').split(/\s+/)
      .map(id=>name(id && root.getElementById ? root.getElementById(id) : null,seen)).filter(Boolean).join(' ');
    return referenced || e.getAttribute('aria-label') ||
      [...(e.labels||[])].map(l=>name(l,seen)).filter(Boolean).join(' ') ||
      (['button','submit','reset'].includes(e.type) ? e.value : '') || e.getAttribute('alt') ||
      (e.tagName==='INPUT' ? '' : [...e.childNodes].map(n=>n.nodeType===3 ? n.textContent :
        n.nodeType===1 && n.getAttribute('aria-hidden')!=='true' ? name(n,seen) : '').join(' ').trim()) ||
      e.getAttribute('title') || e.getAttribute('placeholder') || '';
  };
  const roles=['button','link','checkbox','radio','switch','tab','menuitem','menuitemradio',
    'menuitemcheckbox','option','gridcell','combobox','textbox','searchbox','spinbutton'];
  // A radio or checkbox has a state, not a form value: `value` is usually just "on". Native controls
  // know their checked flag; custom ones say it with aria-checked, including "mixed". Anything else
  // is unknown and stays unlabelled rather than guessed.
  const stateRoles=['radio','checkbox','switch','menuitemradio','menuitemcheckbox'];
  const stateful=(e,rname)=>(e.tagName==='INPUT' && (e.type==='radio' || e.type==='checkbox')) ||
    stateRoles.includes(rname);
  const stateOf=(e,rname)=>{
    if (e.tagName==='INPUT' && (e.type==='radio' || e.type==='checkbox'))
      return {kind:e.type==='radio'?'selected':'checked', value:String(e.checked)};
    if (!stateRoles.includes(rname)) return null;
    const aria=e.getAttribute('aria-checked');
    if (!['true','false','mixed'].includes(aria)) return null;
    return {kind:['radio','menuitemradio'].includes(rname)?'selected':'checked', value:aria};
  };
  const stateLabel=state=>{
    if (!state) return '';
    if (state.value==='mixed') return ' [mixed]';
    const word=state.kind==='selected'?'selected':'checked';
    return state.value==='true'?' ['+word+']':' [not '+word+']';
  };
  // A file input is often hidden behind its own button, so use its label or the nearest button
  // that a person would press to find it.
  const uploadName=e=>{
    const own=name(e).trim();
    if (own) return own;
    let scope=e.parentElement;
    for (let depth=0; scope && depth<3; depth++, scope=scope.parentElement) {
      const buttons=[...scope.querySelectorAll('button,[role="button"],input[type="button"],input[type="submit"]')];
      const found=buttons.find(b=>b!==e && !b.matches(':disabled') && !b.closest('[aria-disabled="true"]'));
      if (found) {
        const text=name(found).trim();
        if (text) return text;
      }
    }
    return '';
  };
  const selector='a[href],button,input,textarea,select,summary,[contenteditable]:not([contenteditable="false"]),'+
    roles.map(role=>'[role="'+role+'"]').join(',');
  const role = e => {
    const explicit=e.getAttribute('role');
    if (roles.includes(explicit)) return explicit;
    if (e.tagName==='BUTTON' || e.tagName==='SUMMARY') return 'button';
    if (e.tagName==='A') return 'link';
    if (e.tagName==='SELECT') return 'combobox';
    if (e.tagName==='TEXTAREA' || e.isContentEditable) return 'textbox';
    if (e.tagName==='INPUT') {
      if (['checkbox','radio'].includes(e.type)) return e.type;
      if (['button','submit','reset','image'].includes(e.type)) return 'button';
      if (e.type==='search') return 'searchbox';
      if (e.type==='number') return 'spinbutton';
      if (['text','email','url','tel'].includes(e.type)) return 'textbox';
    }
    return null;
  };
  // One pass over the page in document order, entering open shadow roots and same-origin frames.
  // Each visited node carries the frame it belongs to, so geometry can be mapped back to the top
  // viewport and clipped to the frame that shows it. A frame that cannot be read is counted.
  const top={dx:0,dy:0,clip:{x0:0,y0:0,x1:innerWidth,y1:innerHeight}};
  const elements=[], texts=[], roots=[document]; let frames_skipped=0;
  const stack=[[document.body,top]];
  while (stack.length) {
    const [n,c]=stack.pop(), kids=[];
    if (n.nodeType===3) { texts.push([n,c]); continue; }
    if (n.nodeType===1) {
      if (['SCRIPT','STYLE','NOSCRIPT','TEMPLATE'].includes(n.tagName)) continue;
      if (n.matches(selector) || (cache.allowDrag && n.matches('iframe,canvas'))) elements.push([n,c]);
      if (frameTags.includes(n.tagName)) {
        const inner=frameDocument(n);
        if (!inner) { frames_skipped++; continue; }
        if (!visible(n)) continue;
        cache.patch?.(inner.defaultView);
        roots.push(inner);
        const o=frameOrigin(n), x0=c.dx+o.x, y0=c.dy+o.y;
        kids.push([inner.body,{dx:x0,dy:y0,clip:{x0:Math.max(c.clip.x0,x0),y0:Math.max(c.clip.y0,y0),
          x1:Math.min(c.clip.x1,x0+o.w),y1:Math.min(c.clip.y1,y0+o.h)}}]);
      }
      if (n.shadowRoot) { kids.push([n.shadowRoot,c]); roots.push(n.shadowRoot); }
    } else if (n.nodeType!==11) continue;
    for (const k of n.childNodes) kids.push([k,c]);
    for (let i=kids.length-1; i>=0; i--) stack.push(kids[i]);
  }
  const inside = (x,y,c) => x>=c.clip.x0 && y>=c.clip.y0 && x<c.clip.x1 && y<c.clip.y1;
  // Split by what each part proves, so a stale decision can say which of them moved rather than
  // reporting that something, somewhere, did: `origin` is the document, `route` is the page within
  // it, `view` is the viewport, and `form` is the state of every field.
  //
  // The route deliberately drops the query string. Sites rewrite it constantly to hold state — a
  // flight form puts the whole itinerary in `?tfs=` and rewrites it on every keystroke — and
  // comparing the full URL rejected decisions about controls that had not moved. A real navigation
  // still shows up: the path changes, or the document does, or the nodes are rebuilt and the
  // element's own identity changes with them.
  //
  // Fields are read live from every root the last walk found, so a field that appears or changes
  // inside a shadow root or a frame moves the key just as one in the document does.
  cache.roots=roots;
  const liveFields=()=>(cache.roots||[document]).flatMap(r=>{
    try { return r.isConnected===false ? [] : [...r.querySelectorAll('input,textarea,select')]; } catch (_) { return []; }
  });
  cache.pageKey=()=>({origin:performance.timeOrigin,route:location.origin+location.pathname,view:[scrollX,scrollY,innerWidth,innerHeight],
    form:liveFields().filter(safe)
      .map(e=>[identity(e),e.value,e.checked,e.selectedIndex,e.disabled,e.readOnly])});
  cache.guard=e=>{
    // A file input hidden behind its button is still a usable target for upload.
    const usable=e?.isConnected && (visible(e) || (e.tagName==='INPUT' && e.type==='file'));
    if (!usable) return null;
    const scope=e.closest('form,dialog,[role="dialog"],article,li,tr,[role="row"]') || e.parentElement;
    return {self:[identity(e),role(e),name(e),e.value??null,e.checked??null,e.selectedIndex??null,
      e.readOnly??null,e.matches(':disabled'),e.getAttribute('aria-disabled'),
      e.getAttribute('aria-expanded'),e.getAttribute('aria-checked'),e.getAttribute('aria-selected'),
      e.getAttribute('href')],scope:scope?.innerText?.slice(0,6000)||''};
  };
  const actions=[], extras=[]; let open_popup=false;
  for (const [e,c] of elements) {
    if (e.tagName==='INPUT' && e.type==='file') {
      if (e.matches(':disabled') || e.closest('[aria-disabled="true"],[inert]')) continue;
      const local=e.getBoundingClientRect(), accept=(e.getAttribute('accept')||'').trim();
      const multiple=e.multiple===true;
      let label=uploadName(e)||'Choose file';
      if (accept) label+=' [accept: '+accept+']';
      if (multiple) label+=' [multiple]';
      const upload={node:identity(e),role:'file',kind:'upload',label,
        rect:{x:local.x+c.dx,y:local.y+c.dy,w:local.width,h:local.height}};
      if (accept) upload.accept=accept;
      if (multiple) upload.multiple=true;
      actions.push(upload);
      continue;
    }
    if (!safe(e) || !visible(e) || e.matches(':disabled') || e.closest('[aria-disabled="true"]')) continue;
    const local=e.getBoundingClientRect(), r={x:local.x+c.dx,y:local.y+c.dy,width:local.width,height:local.height};
    const x=r.x+r.width/2, y=r.y+r.height/2, rname=role(e);
    if (r.width<=0 || r.height<=0 || !inside(x,y,c)) continue;
    if (cache.allowDrag && r.width>=160 && r.height>=120 &&
        (e.tagName==='CANVAS' || (e.tagName==='IFRAME' && e.contentWindow && !e.contentDocument))) {
      const label=e.tagName==='CANVAS' ? 'canvas' : e.title || e.getAttribute('aria-label') || 'embedded frame';
      actions.push({kind:'drag',node:identity(e),label:'Drag to look around in '+label,rect:{x:r.x,y:r.y,w:r.width,h:r.height}});
    }
    if (!rname) continue;
    if (rname==='gridcell' && e.querySelector('button,[role="button"]')) continue;
    const state=stateOf(e,rname);
    const base={node:identity(e),role:rname,label:(name(e)||rname)+stateLabel(state),
      rect:{x:r.x,y:r.y,w:r.width,h:r.height}};
    for (const key of ['checked','selected','expanded']) {
      const value=e.getAttribute('aria-'+key);
      if (value!==null) base[key]=value;
    }
    if (state) base.checked=state.value;
    else if (stateful(e,rname)) delete base.checked;
    if (base.expanded==='true') open_popup=true;
    if (e.tagName==='SELECT') {
      for (const o of e.options) if (!o.selected && !o.disabled && !o.closest('optgroup[disabled]'))
        actions.push({...base,kind:'select',value:o.value,
          current_value:[...e.selectedOptions].map(o=>o.label).join(', '),label:base.label+' → '+o.label});
    } else {
      const editable=!e.readOnly && e.getAttribute('aria-readonly')!=='true' &&
        (['textbox','searchbox','spinbutton'].includes(rname) ||
          (rname==='combobox' && ['INPUT','TEXTAREA'].includes(e.tagName)));
      const value=stateful(e,rname) ? '' : ('value' in e ? String(e.value) :
        e.isContentEditable || rname==='combobox' ? e.innerText.trim() : '');
      actions.push({...base,kind:editable?'fill':'click',value});
      if (editable) actions.push({...base,kind:'click',value,label:'Open '+base.label});
      // Keys a person would press in this control. Enter submits a single-line field; the arrows
      // move through a list a combobox has open. A multi-line field takes Enter as a new line, so
      // it is not offered there.
      if (editable && e.tagName!=='TEXTAREA' && !e.isContentEditable)
        extras.push({...base,kind:'key',key:'Enter',value,label:'Press Enter in '+base.label});
      if (rname==='combobox' && base.expanded==='true') for (const key of ['ArrowDown','ArrowUp'])
        extras.push({...base,kind:'key',key,value,label:'Press '+key+' in '+base.label});
      // Menus that open on hover answer pointer events, not :hover, so only controls that declare
      // a popup are worth offering it on.
      const popup=e.getAttribute('aria-haspopup');
      if (popup && popup!=='false' && base.expanded!=='true')
        extras.push({...base,kind:'hover',value,label:'Hover '+base.label});
    }
  }
  const words=[], range=document.createRange(); let length=0;
  for (const [node,c] of texts) {
    if (length>=6000) break;
    const value=node.textContent.trim(), parent=node.parentElement;
    if (!value || !parent || !visible(parent)) continue;
    range.selectNodeContents(node); const local=range.getBoundingClientRect();
    const r={left:local.left+c.dx,top:local.top+c.dy,right:local.right+c.dx,bottom:local.bottom+c.dy};
    if (local.width>0 && local.height>0 && r.bottom>c.clip.y0 && r.top<c.clip.y1 && r.right>c.clip.x0 && r.left<c.clip.x1) {
      words.push(value); length+=value.length;
    }
  }
  const text=words.join('\n').slice(0,6000), height=document.documentElement.scrollHeight;
  const page_key=cache.pageKey(), guards={};
  const omitted_actions=Math.max(0,actions.length+extras.length-250);
  actions.push(...extras);
  actions.splice(250);
  for (const a of actions) if (!(a.node in guards)) guards[a.node]=cache.guard(cache.nodes.get(a.node));
  // Dialogs the page asked for while Wrangle held it. They never block: an alert is noted, a
  // confirm is answered Cancel, and a prompt is answered with nothing. A confirm the page asked for
  // can be allowed once, by message, and the control that raised it pressed again.
  const dialogs=(cache.dialogs||[]).slice(-5);
  const pending=dialogs.filter(d=>d.type==='confirm').pop();
  const dialog_actions=pending?.answer==='cancel' && !(cache.dialogAllow && cache.dialogAllow.message===pending.message) ?
    [{kind:'dialog',message:pending.message,label:'Allow the next confirm: '+JSON.stringify(pending.message.slice(0,80))}] : [];
  // Compare meaning and identity. Geometry is always resolved and hit-tested just before input.
  const semantics=actions.map(({rect,...action})=>action);
  const marker=[performance.timeOrigin,location.href,scrollX,scrollY,innerWidth,innerHeight,
    document.title,text,semantics,page_key.form,dialogs.length,cache.dialogAllow?.message||null];
  actions.forEach((a,i)=>a.id='e'+(i+1));
  const delta = Math.max(120, Math.round(innerHeight*0.5));
  if (scrollY+innerHeight<height-2) actions.push({id:'scroll_down',kind:'scroll',label:'Scroll down',delta});
  if (scrollY>0) actions.push({id:'scroll_up',kind:'scroll',label:'Scroll up',delta:-delta});
  // Escape is only worth offering when there is something for it to close.
  if (open_popup || [...document.querySelectorAll('dialog[open],[role="dialog"],[role="alertdialog"],[aria-modal="true"]')].some(visible))
    actions.push({id:'escape',kind:'key',key:'Escape',label:'Press Escape'});
  dialog_actions.forEach(a=>actions.push({id:'allow_confirm',...a}));
  actions.push({id:'wait',kind:'wait',label:'Wait for the page to update'});
  return {url:location.href,title:document.title,w:innerWidth,h:innerHeight,ow:outerWidth,oh:outerHeight,text,
    scroll:{y:scrollY,height},actions,marker,page_key,guards,omitted_actions,frames_skipped,
    dialogs:dialogs.map(({type,message,answer,at})=>({type,message,answer,at}))};
})()
