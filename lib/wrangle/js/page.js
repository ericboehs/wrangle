// Runs inside the scoped Safari tab. Code-owned: the model never contributes JavaScript, only an observed action id.
// Receives the request as a JSON literal and `snapshot` as the shared observation thunk. Always returns a JSON string.
(request, takeSnapshot) => {
  const snapshot = () => {
    window.__wrangle.allowDrag = request.allow_drag === true;
    return takeSnapshot();
  };
  const reply = (value) => JSON.stringify(value);
  const observed = () => {
    const state = snapshot();
    return state ? reply({ status: 'ok', state }) : reply({ status: 'navigating' });
  };
  const KEY_CODES = { Enter: 13, Escape: 27, ArrowDown: 40, ArrowUp: 38 };
  const FRAME_TAGS = ['IFRAME', 'FRAME'];
  const frameDocument = (frame) => {
    try {
      return frame.contentDocument && frame.contentDocument.body ? frame.contentDocument : null;
    } catch (error) {
      return null;
    }
  };
  const up = (node) =>
    node.parentNode && node.parentNode.nodeType === 11 && node.parentNode.host ? node.parentNode.host : node.parentElement;

  // A page dialog blocks the script that raised it, and with it the Apple Event that is waiting on
  // that script, so a click that raises one would never return. While Wrangle holds a document its
  // dialogs answer at once: an alert is noted, a confirm is Cancel unless that exact message was
  // allowed, and a prompt is answered with nothing. Every one is reported in the next observation.
  const installDialogs = (cache) => {
    cache.patch = (view) => {
      try {
        if (!view || view.__wrangleDialogs) return;
        view.__wrangleDialogs = { alert: view.alert, confirm: view.confirm, prompt: view.prompt };
      } catch (error) {
        return;
      }
      (cache.patched ||= []).push(view);
      const note = (type, message, answer) => {
        const list = (cache.dialogs ||= []);
        list.push({ type, message: String(message ?? '').slice(0, 500), answer, at: Date.now() });
        if (list.length > 20) list.shift();
      };
      view.alert = function alert(message) {
        note('alert', message, 'shown');
      };
      view.confirm = function confirm(message) {
        const text = String(message ?? '').slice(0, 500);
        const allowed = cache.dialogAllow;
        if (allowed && allowed.message === text) {
          cache.dialogAllow = null;
          note('confirm', text, 'ok');
          return true;
        }
        note('confirm', text, 'cancel');
        return false;
      };
      view.prompt = function prompt(message) {
        note('prompt', message, 'cancel');
        return null;
      };
    };
    cache.patch(window);
  };

  if (request.op === 'install') {
    installDialogs((window.__wrangle ||= { ids: new WeakMap(), nodes: new Map(), next: 1 }));
    const state = snapshot();
    if (!state) return reply({ status: 'navigating' });
    // snapshot() creates the cache; the epoch marks this exact document as the one the session bound to.
    window.__wrangle.epoch = request.epoch;
    return reply({ status: 'ok', state });
  }

  const cache = window.__wrangle;
  if (!cache || cache.epoch !== request.epoch) return reply({ status: 'epoch_lost' });

  if (request.op.startsWith('upload_')) return reply(uploadOp(request, cache));
  if (request.op === 'observe') return observed();
  if (request.op === 'marker') {
    const state = snapshot();
    return state ? reply({ status: 'ok', marker: state.marker }) : reply({ status: 'navigating' });
  }
  if (request.op === 'guard') {
    const element = cache.nodes.get(request.node);
    return reply({ status: 'ok', guard: [cache.pageKey(), element ? cache.guard(element) : null] });
  }
  if (request.op === 'probe') return reply({ status: 'ok', act: cache.act || null });
  // Read-only: where an observed control is drawn on screen, so a watcher's pointer can glide there
  // before the action. Safari's toolbar sits above the viewport and its frame has no side chrome.
  if (request.op === 'scroll_y') return reply({ status: 'ok', y: scrollY });
  if (request.op === 'colors') {
    const target = cache.nodes.get(request.node);
    if (!target?.isConnected) return reply({ status: 'blocked', reason: 'target' });
    const parse = css => {
      if (/^#[a-f0-9]{6}$/i.test(css)) return { css, hex: css.toUpperCase(), alpha: 1 };
      const match = /^(rgba?\(|color\(srgb\s+)(.+)\)$/.exec(css);
      if (!match) return;
      const unit = match[1].startsWith('color') ? 1 : 255;
      const values = match[2].trim().split(/[\s,/]+/).map((v, i) =>
        v.endsWith('%') ? parseFloat(v) / 100 : Number(v) / (i === 3 ? 1 : unit));
      const alpha = values[3] ?? 1;
      if (!values.every(Number.isFinite) || alpha <= 0) return;
      const hex = values.slice(0, 3).map(v => Math.round(Math.min(1, Math.max(0, v)) * 255)
        .toString(16).padStart(2, '0')).join('').toUpperCase();
      return { css, hex: '#' + hex, alpha };
    };
    const style = getComputedStyle(target);
    const colors = { text: parse(style.color) };
    let depth = 0;
    for (let el = target; el; el = up(el), depth++) {
      const background = parse(getComputedStyle(el).backgroundColor);
      if (background) {
        colors.background = { ...background, depth };
        break;
      }
    }
    if (parseFloat(style.borderTopWidth) > 0 && !['none', 'hidden'].includes(style.borderTopStyle))
      colors.border = parse(style.borderTopColor);
    if (target.localName === 'input' && target.type === 'color') colors.value = parse(target.value);
    return reply({ status: 'ok', colors });
  }
  if (request.op === 'locate' || request.op === 'viewport') {
    const left = screenX + (outerWidth - innerWidth) / 2;
    const top = screenY + (outerHeight - innerHeight);
    if (request.op === 'viewport') return reply({ status: 'ok', x: left + innerWidth / 2, y: top + innerHeight / 2 });
    const target = request.node == null ? null : cache.nodes.get(request.node);
    const rect = target && target.isConnected ? cache.rectOf(target) : null;
    if (!rect) return reply({ status: 'blocked', reason: 'target' });
    if (request.drag && cache.hit(rect.x + rect.width / 2, rect.y + rect.height / 2) !== target)
      return reply({ status: 'blocked', reason: 'covered' });
    // The overlay captions typed text, so it is told when the field holds a secret it must not show.
    const named = [target.name, target.id, target.getAttribute?.('aria-label'), target.placeholder].join(' ');
    const secret = target.type === 'password' || /password|one-time-code|cc-/i.test(target.autocomplete || '') ||
      /password|passcode|security code|\bpin\b/i.test(named);
    return reply({ status: 'ok', x: left + rect.x + rect.width / 2, y: top + rect.y + rect.height / 2, w: rect.width, h: rect.height, secret });
  }
  // Hand the page its own dialogs back. A tab that was lent to Wrangle goes back the way it came.
  if (request.op === 'release') {
    for (const view of cache.patched || []) {
      try {
        Object.assign(view, view.__wrangleDialogs);
        delete view.__wrangleDialogs;
      } catch (error) {
        // A frame that has gone away took its patch with it.
      }
    }
    cache.patched = [];
    cache.patch = null;
    return reply({ status: 'ok' });
  }
  if (request.op === 'read') return reply(readAll(request));
  // Read-only: where each given secret is drawn, in viewport CSS pixels, so a screenshot can be
  // masked before anyone sees it. The values come from Wrangle's own redaction, never from a model.
  if (request.op === 'secret_rects') return reply({ status: 'ok', rects: secretRects(request.values) });
  if (request.op !== 'act') return reply({ status: 'unsupported' });

  // File uploads arrive in base64 chunks, are assembled into File objects in the page, and are
  // handed to the input through DataTransfer. The chunks live only in the cache until finish or
  // abort, so a failed transfer leaves nothing behind.
  function dropUpload(cache, id) {
    const pending = cache.uploads && cache.uploads.get(id);
    if (!pending) return;
    for (const file of pending.files) file.chunks = [];
    cache.uploads.delete(id);
  }

  function decodeBase64(text) {
    const binary = atob(text);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return bytes;
  }

  function uploadElement(cache, node) {
    const element = cache.nodes.get(node);
    if (!element || !element.isConnected || element.tagName !== 'INPUT' || element.type !== 'file' ||
        element.matches(':disabled') || element.closest('[aria-disabled="true"],[inert]')) return null;
    return element;
  }

  function uploadOp(request, cache) {
    if (request.op === 'upload_begin') {
      if (!uploadElement(cache, request.node)) return { status: 'blocked', reason: 'target' };
      const uploads = (cache.uploads ||= new Map());
      if (uploads.has(request.upload_id) || !Array.isArray(request.files) || !request.files.length)
        return { status: 'blocked', reason: 'upload' };
      uploads.set(request.upload_id, {
        node: request.node,
        files: request.files.map(f => ({ name: f.name, mime: f.mime || '', size: f.size, chunks: [], total: 0 })),
      });
      return { status: 'ok' };
    }
    if (request.op === 'upload_abort') {
      dropUpload(cache, request.upload_id);
      return { status: 'ok' };
    }
    const pending = cache.uploads && cache.uploads.get(request.upload_id);
    if (!pending) return { status: 'blocked', reason: 'upload' };
    if (request.op === 'upload_chunk') {
      const file = pending.files[request.file];
      if (!file) return { status: 'blocked', reason: 'upload' };
      const bytes = decodeBase64(request.data);
      if (file.total + bytes.length > file.size) {
        dropUpload(cache, request.upload_id);
        return { status: 'blocked', reason: 'upload' };
      }
      file.chunks.push(bytes);
      file.total += bytes.length;
      return { status: 'ok' };
    }
    if (request.op !== 'upload_finish') return { status: 'unsupported' };
    const element = uploadElement(cache, pending.node);
    if (!element) {
      dropUpload(cache, request.upload_id);
      return { status: 'blocked', reason: 'target' };
    }
    if (!pending.files.every(file => file.total === file.size)) {
      dropUpload(cache, request.upload_id);
      return { status: 'blocked', reason: 'upload' };
    }
    let taken = [];
    let accepted = false;
    try {
      const files = pending.files.map(file => new File(file.chunks, file.name, { type: file.mime }));
      const transfer = new DataTransfer();
      for (const file of files) transfer.items.add(file);
      element.files = transfer.files;
      // Read the state at the moment of assignment: a page may clear the input in its change
      // handler, and that is not a failed upload.
      taken = [...element.files].map(file => ({ name: file.name, size: file.size }));
      accepted = taken.length === pending.files.length &&
        taken.every((file, i) => file.name === pending.files[i].name && file.size === pending.files[i].size);
    } catch (error) {
      dropUpload(cache, request.upload_id);
      return { status: 'blocked', reason: 'upload' };
    }
    dropUpload(cache, request.upload_id);
    const view = element.ownerDocument.defaultView;
    element.dispatchEvent(new view.Event('input', { bubbles: true, composed: true }));
    element.dispatchEvent(new view.Event('change', { bubbles: true, composed: true }));
    return { status: 'executed', upload: { accepted, files: taken } };
  }

  // The page's whole text, not the viewport's: what a reader would get by scrolling from top to
  // bottom, through open shadow roots and same-origin frames, with block boundaries kept as lines.
  // Text nodes and fields that hold a secret, as viewport rectangles. A secret split across elements
// (highlighted, or wrapped in spans) is found through the innermost element whose text holds it,
// which may mask more than the secret: over-masking is the safe direction.
function secretRects(values) {
  if (!Array.isArray(values)) return [];
  const wanted = values.filter((v) => typeof v === 'string' && v.length >= 8 && v.length <= 8192).slice(0, 64);
  const roots = [document];
  const out = [];
  const add = (index, rect) => {
    if (!rect || rect.width < 1 || rect.height < 1) return;
    if (rect.bottom < 0 || rect.right < 0 || rect.top > innerHeight || rect.left > innerWidth) return;
    out.push({ index, x: rect.left, y: rect.top, w: rect.width, h: rect.height });
  };
  for (let r = 0; r < roots.length && r < 200; r++) {
    const root = roots[r];
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
    for (let node = walker.currentNode; node; node = walker.nextNode()) {
      if (node.nodeType === Node.ELEMENT_NODE) {
        if (node.shadowRoot) roots.push(node.shadowRoot);
        const value = typeof node.value === 'string' ? node.value : null;
        if (value && /^(INPUT|TEXTAREA)$/.test(node.tagName)) {
          wanted.forEach((secret, index) => { if (value.includes(secret)) add(index, node.getBoundingClientRect()); });
        }
        continue;
      }
      const text = node.nodeValue || '';
      wanted.forEach((secret, index) => {
        for (let at = text.indexOf(secret); at >= 0; at = text.indexOf(secret, at + secret.length)) {
          const range = document.createRange();
          range.setStart(node, at);
          range.setEnd(node, at + secret.length);
          Array.from(range.getClientRects()).forEach((rect) => add(index, rect));
        }
      });
    }
  }
  wanted.forEach((secret, index) => {
    if (out.some((rect) => rect.index === index)) return;
    let inner = null;
    for (const element of document.querySelectorAll('body *')) {
      if ((element.textContent || '').includes(secret)) inner = element;
    }
    if (inner) add(index, inner.getBoundingClientRect());
  });
  return out;
}

function readAll(request) {
    const offset = Math.max(0, Math.floor(Number(request.offset) || 0));
    const limit = Math.min(Math.max(1, Math.floor(Number(request.limit) || 20000)), 200000);
    const displays = new Map();
    const shown = new Map();
    const displayOf = (element) => {
      if (!displays.has(element)) displays.set(element, element.ownerDocument.defaultView.getComputedStyle(element).display);
      return displays.get(element);
    };
    const blockOf = (element) => {
      for (let node = element; node; node = up(node)) {
        const display = displayOf(node);
        if (!display.startsWith('inline') && display !== 'contents') return node;
      }
      return null;
    };
    const visible = (element) => {
      if (!shown.has(element)) shown.set(element, cache.visible ? cache.visible(element) : true);
      return shown.get(element);
    };
    const parts = [];
    let total = 0;
    let lastBlock = null;
    const stack = [document.body];
    while (stack.length && total < 1000000) {
      const node = stack.pop();
      if (node.nodeType === 3) {
        const value = node.textContent.replace(/\s+/g, ' ').trim();
        const parent = node.parentElement;
        if (!value || !parent || !visible(parent)) continue;
        const block = blockOf(parent);
        const joint = parts.length === 0 ? '' : block === lastBlock ? ' ' : '\n';
        parts.push(joint + value);
        total += joint.length + value.length;
        lastBlock = block;
        continue;
      }
      const kids = [];
      if (node.nodeType === 1) {
        if (['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE'].includes(node.tagName)) continue;
        if (FRAME_TAGS.includes(node.tagName)) {
          const inner = frameDocument(node);
          if (inner) kids.push(inner.body);
        }
        if (node.shadowRoot) kids.push(node.shadowRoot);
      } else if (node.nodeType !== 11) continue;
      for (const kid of node.childNodes) kids.push(kid);
      for (let index = kids.length - 1; index >= 0; index--) stack.push(kids[index]);
    }
    const text = parts.join('');
    return {
      status: 'ok',
      url: location.href,
      title: document.title,
      offset,
      total: text.length,
      text: text.slice(offset, offset + limit),
    };
  }

  // The element that has the keyboard, followed into open shadow roots and same-origin frames.
  const focused = () => {
    let active = document.activeElement;
    for (let depth = 0; active && depth < 16; depth++) {
      if (active.shadowRoot && active.shadowRoot.activeElement) active = active.shadowRoot.activeElement;
      else if (FRAME_TAGS.includes(active.tagName) && frameDocument(active)) active = frameDocument(active).activeElement;
      else break;
    }
    return active || document.body;
  };

  const action = request.action;
  if (action.kind === 'scroll') {
    cache.act = { nonce: request.nonce, kind: 'scroll', phase: 'started' };
    const amount = request.amount;
    const top = Number.isFinite(amount) && amount >= 0.1 && amount <= 5
      ? Math.sign(action.delta) * Math.round(innerHeight * amount) : action.delta;
    scrollBy({ top, left: 0, behavior: request.smooth === true ? 'smooth' : 'instant' });
    cache.act.phase = 'finished';
    return reply({ status: 'executed' });
  }

  // Allowing a confirm changes nothing on the page by itself. It arms one answer, for one message
  // the page was seen to ask, and the control that asked is then pressed again like any other.
  if (action.kind === 'dialog') {
    const asked = (cache.dialogs || []).some((entry) => entry.type === 'confirm' && entry.message === action.message);
    if (!asked) return reply({ status: 'blocked', reason: 'dialog' });
    cache.act = { nonce: request.nonce, kind: 'dialog', phase: 'started' };
    cache.dialogAllow = { message: action.message };
    cache.act.phase = 'finished';
    return reply({ status: 'executed' });
  }

  if (action.kind === 'key' && !(action.key in KEY_CODES)) return reply({ status: 'blocked', reason: 'key' });

  // A key with no node goes wherever the keyboard already is, which is where a person's would go.
  const element = action.kind === 'key' && action.node == null ? focused() : cache.nodes.get(action.node);
  const view = element && element.ownerDocument && element.ownerDocument.defaultView;
  if (
    !element ||
    !element.isConnected ||
    !view ||
    (action.node != null &&
      (element.matches(':disabled') ||
        element.closest('[aria-disabled="true"],[inert]') ||
        !element.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })))
  ) {
    return reply({ status: 'blocked', reason: 'target' });
  }
  if (action.kind === 'fill' && (element.readOnly || element.getAttribute('aria-readonly') === 'true')) {
    return reply({ status: 'blocked', reason: 'readonly' });
  }
  // Geometry in the top viewport, so a control inside a frame is measured where it is drawn.
  const rect = action.node == null ? null : cache.rectOf(element);
  if (action.node != null && !rect) return reply({ status: 'blocked', reason: 'target' });
  const x = rect ? rect.x + rect.width / 2 : 0;
  const y = rect ? rect.y + rect.height / 2 : 0;
  if (rect && (!rect.width || !rect.height || x < 0 || y < 0 || x >= innerWidth || y >= innerHeight)) {
    return reply({ status: 'blocked', reason: 'offscreen' });
  }
  // Everything driven by a pointer must be the thing at those coordinates, or the click lands on
  // whatever is on top. A select is not: it is driven by assigning value and dispatching
  // input/change. Styled dropdowns hide the native control under an overlay — Amazon's sort is one —
  // so hit-testing it would make the most common select on the web permanently unactionable. A key
  // goes to the focused control whatever is drawn over it, so it is not hit-tested either.
  if (['click', 'fill', 'hover'].includes(action.kind) && !cache.within(element, cache.hit(x, y))) {
    return reply({ status: 'blocked', reason: 'covered' });
  }
  if (action.kind === 'select') {
    const selectable =
      element.tagName === 'SELECT' &&
      [...element.options].some(
        (option) => option.value === action.value && !option.disabled && !option.closest('optgroup[disabled]')
      );
    if (!selectable) return reply({ status: 'blocked', reason: 'option' });
  }

  // From here a mutation is about to happen. The nonce lets the caller learn how far it got if the bridge dies.
  // A toolbar click must not blur the editor before its mousedown/click handlers run.
  const keepFocus = cache.act?.selection != null && cache.nodes.get(cache.act.selection) === focused();
  cache.act = { nonce: request.nonce, kind: action.kind, phase: 'started' };

  if (action.kind === 'select') {
    element.value = action.value;
    element.dispatchEvent(new view.Event('input', { bubbles: true }));
    element.dispatchEvent(new view.Event('change', { bubbles: true }));
    cache.act.phase = 'finished';
    return reply({ status: element.value === action.value ? 'executed' : 'unconfirmed' });
  }

  if (action.kind === 'fill' && request.range) {
    const blocked = () => reply({ status: 'blocked', reason: 'range' });
    const rich = element.isContentEditable;
    if (!rich && !(element.tagName === 'TEXTAREA' ||
        (element.tagName === 'INPUT' && ['text', 'search', 'url', 'tel', 'password'].includes(element.type)))) {
      return blocked();
    }
    const [start, end] = request.range;
    // Public offsets count Unicode code points; DOM offsets count UTF-16 code units.
    const password = element.type === 'password';
    const chars = Array.from(rich ? element.textContent : element.value);
    if (end > chars.length) return blocked();
    const from = chars.slice(0, start).join('').length;
    const to = from + chars.slice(start, end).join('').length;
    element.focus({ preventScroll: true });
    if (focused() !== element) return blocked();
    if (rich) {
      const doc = element.ownerDocument;
      const walker = doc.createTreeWalker(element, view.NodeFilter.SHOW_TEXT);
      const range = doc.createRange();
      let offset = 0;
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        const next = offset + node.length;
        if (offset <= from && from < next) range.setStart(node, from - offset);
        if (to <= next) {
          range.setEnd(node, to - offset);
          break;
        }
        offset = next;
      }
      if (range.collapsed) return blocked();
      const selection = view.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      if (selection.isCollapsed) return blocked();
    } else {
      element.setSelectionRange(from, to);
      if (element.selectionStart !== from || element.selectionEnd !== to) return blocked();
    }
    // Editors such as ProseMirror read the DOM selection on selectionchange, which Safari may deliver
    // late (or not at all) for a script-set range; fire it now so a following toolbar click sees it.
    element.ownerDocument.dispatchEvent(new view.Event('selectionchange'));
    const live = rich && view.getSelection();
    if (rich && (!live.rangeCount || !element.contains(live.anchorNode) || !element.contains(live.focusNode))) {
      return blocked();
    }
    const selected = rich ? live.getRangeAt(0).toString() : element.value.slice(element.selectionStart, element.selectionEnd);
    if (!selected) return blocked();
    cache.act.selection = action.node;
    cache.act.phase = 'finished';
    const result = { status: 'executed', selected_length: Array.from(selected).length };
    if (!password) result.selected_text = selected;
    return reply(result);
  }

  if (action.kind === 'fill') {
    const text = request.text;
    const normal = (value) => String(value).replace(/\s+/g, ' ').trim();
    element.focus({ preventScroll: true });
    if (element.isContentEditable) {
      // Rich editors keep their own model of the document and throw away text written under them.
      // insertText goes through the editing pipeline they listen to, as typing or a paste would.
      let inserted = false;
      try {
        view.getSelection().selectAllChildren(element);
        inserted = element.ownerDocument.execCommand('insertText', false, text);
      } catch (error) {
        inserted = false;
      }
      if (!inserted) {
        element.textContent = text;
        element.dispatchEvent(
          new view.InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: text })
        );
      }
      cache.act.phase = 'finished';
      return reply({ status: normal(element.innerText).includes(normal(text)) ? 'executed' : 'unconfirmed' });
    }
    const prototype =
      element instanceof view.HTMLTextAreaElement ? view.HTMLTextAreaElement.prototype : view.HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(prototype, 'value')?.set;
    if (setter) setter.call(element, text);
    else element.value = text;
    element.dispatchEvent(new view.InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: text }));
    element.dispatchEvent(new view.Event('change', { bubbles: true }));
    cache.act.phase = 'finished';
    return reply({ status: element.value === text ? 'executed' : 'unconfirmed' });
  }

  if (action.kind === 'key') {
    const key = action.key;
    if (action.node != null && typeof element.focus === 'function') element.focus({ preventScroll: true });
    const event = (type) => {
      const made = new view.KeyboardEvent(type, { key, code: key, bubbles: true, cancelable: true, composed: true, view });
      // Older listeners still read the numeric codes, which the constructor cannot set.
      for (const legacy of ['keyCode', 'which']) Object.defineProperty(made, legacy, { get: () => KEY_CODES[key] });
      return made;
    };
    const down = element.dispatchEvent(event('keydown'));
    let pressed = false;
    if (key === 'Enter' && down) pressed = element.dispatchEvent(event('keypress'));
    // Synthetic keys have no default action, so Enter's one is performed here: implicit submission,
    // which presses the form's default button, or submits a form whose only field this is.
    if (pressed && element.tagName === 'INPUT' && element.form) {
      const form = element.form;
      const button = [...form.elements].find((control) =>
        control.matches('button:not([type]),button[type="submit"],input[type="submit"],input[type="image"]')
      );
      if (button) {
        if (!button.matches(':disabled')) button.click();
      } else {
        const blocking = [...form.elements].filter(
          (control) =>
            control.tagName === 'INPUT' &&
            !['button', 'submit', 'reset', 'image', 'checkbox', 'radio', 'hidden', 'file', 'range', 'color'].includes(
              control.type
            )
        );
        if (blocking.length === 1) form.requestSubmit();
      }
    }
    if (element.isConnected) element.dispatchEvent(event('keyup'));
    cache.act.phase = 'finished';
    return reply({ status: 'executed' });
  }

  const pointer = {
    bubbles: true,
    cancelable: true,
    composed: true,
    view,
    detail: 1,
    clientX: x - (rect.x - element.getBoundingClientRect().x),
    clientY: y - (rect.y - element.getBoundingClientRect().y),
    button: 0,
    pointerId: 1,
    pointerType: 'mouse',
    isPrimary: true,
  };

  if (action.kind === 'hover') {
    const entering = { ...pointer, bubbles: false, detail: 0, buttons: 0 };
    element.dispatchEvent(new view.PointerEvent('pointerover', { ...pointer, detail: 0, buttons: 0 }));
    element.dispatchEvent(new view.PointerEvent('pointerenter', entering));
    element.dispatchEvent(new view.MouseEvent('mouseover', { ...pointer, detail: 0, buttons: 0 }));
    element.dispatchEvent(new view.MouseEvent('mouseenter', entering));
    element.dispatchEvent(new view.PointerEvent('pointermove', { ...pointer, detail: 0, buttons: 0 }));
    element.dispatchEvent(new view.MouseEvent('mousemove', { ...pointer, detail: 0, buttons: 0 }));
    cache.act.phase = 'finished';
    return reply({ status: 'executed' });
  }

  // A window Wrangle opened holds one tab, so a link that would open another is followed in place
  // instead of turning into a second tab that ends the session. A lent window is never asked to.
  const anchor = request.same_tab ? element.closest('a[href][target]') : null;
  const target = anchor ? anchor.getAttribute('target') : null;
  const retarget = anchor && !['', '_self', '_top', '_parent'].includes(target.toLowerCase());
  if (retarget) anchor.setAttribute('target', '_top');
  try {
    if (!keepFocus && typeof element.focus === 'function' && element.tabIndex >= 0) element.focus({ preventScroll: true });
    element.dispatchEvent(new view.PointerEvent('pointerdown', { ...pointer, buttons: 1 }));
    element.dispatchEvent(new view.MouseEvent('mousedown', { ...pointer, buttons: 1 }));
    element.dispatchEvent(new view.PointerEvent('pointerup', { ...pointer, buttons: 0 }));
    element.dispatchEvent(new view.MouseEvent('mouseup', { ...pointer, buttons: 0 }));
    element.click();
  } finally {
    if (retarget && anchor.isConnected) anchor.setAttribute('target', target);
  }
  cache.act.phase = 'finished';
  return reply({ status: 'executed' });
}
