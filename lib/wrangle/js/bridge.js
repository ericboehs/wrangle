// Persistent JXA bridge for one scoped Safari window. Newline-delimited JSON on stdio.
// Every request names the window it expects. The bridge never searches for a replacement.
ObjC.import('AppKit');

const SAFARI_BUNDLE = 'com.apple.Safari';
// The bundle's main executable, in /Applications on older macOS and in a system cryptex on newer
// releases. Safari's XPC services and other apps' Safari extensions end differently.
const SAFARI_EXECUTABLE = '/Safari.app/Contents/MacOS/Safari';
const MAX_EVAL_RESULT = 4000000;
const POLL_SECONDS = 0.05;
// How long Safari gets to show a new window. Safari#open_window waits this long on top of the page.
const NEW_WINDOW_SECONDS = 10;

// The page function and the observation thunk are code this bridge is given once, never per call.
const scripts = { page: null, snapshot: null };

const stdinHandle = $.NSFileHandle.fileHandleWithStandardInput;
const stdoutHandle = $.NSFileHandle.fileHandleWithStandardOutput;

const escapeNonAscii = (text) =>
  text.replace(/[\u007f-\uffff]/g, (character) => '\\u' + character.charCodeAt(0).toString(16).padStart(4, '0'));

function writeLine(value) {
  const line = escapeNonAscii(JSON.stringify(value)) + '\n';
  stdoutHandle.writeData($(line).dataUsingEncoding($.NSUTF8StringEncoding));
}

function fail(code, message) {
  const error = new Error(message);
  error.bridgeCode = code;
  return error;
}

function sleep(seconds) {
  $.NSThread.sleepForTimeInterval(seconds);
}

function safariInstances() {
  const listed = ObjC.unwrap($.NSWorkspace.sharedWorkspace.runningApplications)
    .filter((application) => ObjC.unwrap(application.bundleIdentifier) === SAFARI_BUNDLE)
    .map((application) => application.processIdentifier);
  return listed.length > 0 ? listed : safariProcesses();
}

// Safari pids from this user's process table. LaunchServices can lose track of running apps (seen
// on macOS 27 after the login session restarted: Safari, Finder, and the Dock all went missing,
// and a relaunched Safari stayed missing), and NSWorkspace then reports no Safari while its windows
// still answer Apple events. Consulted only when NSWorkspace finds none, at the cost of one ps run.
function safariProcesses() {
  const task = $.NSTask.alloc.init;
  task.executableURL = $.NSURL.fileURLWithPath('/bin/ps');
  task.arguments = $(['-x', '-o', 'pid=,comm=']);
  const pipe = $.NSPipe.pipe;
  task.standardInput = $.NSFileHandle.fileHandleWithNullDevice; // Never hand ps the request stream.
  task.standardOutput = pipe;
  task.standardError = $.NSFileHandle.fileHandleWithNullDevice;
  if (!task.launchAndReturnError(null)) return [];
  const data = pipe.fileHandleForReading.readDataToEndOfFile; // Drain before waiting so ps never blocks.
  task.waitUntilExit;
  const listing = ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding)) || '';
  return listing
    .split('\n')
    .map((line) => line.trim().match(/^(\d+)\s+(.+)$/))
    .filter((match) => match && match[2].endsWith(SAFARI_EXECUTABLE))
    .map((match) => Number(match[1]));
}

function safariIsRunning() {
  return safariInstances().length > 0;
}

function safariApp(allowLaunch) {
  if (!allowLaunch && !safariIsRunning()) throw fail('safari_not_running', 'Safari is not running');
  const safari = Application(SAFARI_BUNDLE);
  safari.includeStandardAdditions = false;
  return safari;
}

function windowIds(safari) {
  const ids = [];
  for (const candidate of safari.windows()) {
    try {
      ids.push(candidate.id());
    } catch (error) {
      // A window that disappears mid-enumeration is simply not a candidate.
    }
  }
  return ids;
}

function windowById(safari, id) {
  const target = safari.windows.byId(id);
  try {
    target.id();
  } catch (error) {
    throw fail('window_gone', 'The scoped Safari window no longer exists');
  }
  return target;
}

// A window Wrangle opened (dedicated) holds its session's tab plus any tabs other Wrangle sessions
// opened in it for a lookup (tab mode); the Ruby side counts those as extra_tabs. One more tab than
// that means the user has reclaimed the window, and the session stops. While every tab is Wrangle's,
// a session acts on its own tab, bringing it to the front first, as a person would click back to it.
// A tab handed over by the user (attach) is never switched: a different current tab there means the
// user moved on, and the session refuses.
function ownsWindow(scope) {
  return (scope.mode === 'dedicated' || scope.mode === 'tab') && typeof scope.tab_index === 'number';
}

function allowedTabs(scope) {
  return 1 + (Number.isInteger(scope.extra_tabs) && scope.extra_tabs > 0 ? scope.extra_tabs : 0);
}

// The owned-window check, shared by the full scope check and the eval hot path. One tab (the usual
// case) costs one Apple Event: the only tab is necessarily the current one.
function ownedTabIndex(target, scope) {
  let tabCount;
  try {
    tabCount = target.tabs.length;
  } catch (error) {
    throw fail('window_gone', 'The scoped Safari window no longer answers');
  }
  if (tabCount > allowedTabs(scope)) {
    throw fail('scope_changed', `The dedicated Safari window now holds ${tabCount} tabs`);
  }
  if (tabCount === 1) return 1;
  let index;
  try {
    index = target.currentTab.index();
  } catch (error) {
    throw fail('window_gone', 'The scoped Safari window no longer answers');
  }
  return index === scope.tab_index ? index : showOwnTab(target, scope, tabCount);
}

function showOwnTab(target, scope, knownCount) {
  let count = knownCount;
  try {
    if (count === null) count = target.tabs.length;
  } catch (error) {
    throw fail('window_gone', 'The scoped Safari window no longer answers');
  }
  if (scope.tab_index < 1 || scope.tab_index > count) throw fail('scope_changed', "The session's tab is gone");
  try {
    target.currentTab = target.tabs[scope.tab_index - 1];
    return target.currentTab.index();
  } catch (error) {
    throw fail('scope_changed', "The session's tab could not be brought to the front");
  }
}

// Open a tab in a window another Wrangle session opened, for a lookup beside the page that session
// drives. The new tab is current when it returns; the other session switches back when it acts.
function openTab(request) {
  if (typeof request.url !== 'string' || !request.url) throw fail('bad_request', 'open needs a url');
  if (typeof request.window_id !== 'number') throw fail('bad_request', 'A tab needs the window_id it opens in');
  const safari = safariApp(false);
  const target = windowById(safari, request.window_id);
  try {
    target.tabs.push(safari.Tab({ url: request.url }));
    target.currentTab = target.tabs[target.tabs.length - 1];
  } catch (error) {
    throw fail('open_failed', 'Safari did not open the tab');
  }
  return settleWindow(safari, target, request, null, null);
}

// Apple Events cost about 17ms each, so the hot path reads unresolved specifiers and never more than it must.
function scopedTab(scope) {
  if (!scope || typeof scope.window_id !== 'number') throw fail('bad_request', 'A scope needs a window_id');
  const safari = safariApp(false);
  const target = safari.windows.byId(scope.window_id);
  const wantsUrl = typeof scope.url === 'string';
  let index;
  let url = null;
  if (ownsWindow(scope)) {
    index = ownedTabIndex(target, scope);
  } else {
    try {
      if (scope.mode === 'dedicated' && target.tabs.length !== 1) {
        throw fail('scope_changed', `The dedicated Safari window now holds ${target.tabs.length} tabs`);
      }
      index = target.currentTab.index();
      if (wantsUrl) url = target.currentTab.url() || '';
    } catch (error) {
      if (error && error.bridgeCode === 'scope_changed') throw error;
      throw fail('window_gone', 'The scoped Safari window no longer answers');
    }
  }
  if (typeof scope.tab_index === 'number' && index !== scope.tab_index) {
    throw fail('scope_changed', 'A different tab is now current in the scoped Safari window');
  }
  if (wantsUrl && url !== scope.url) {
    throw fail('scope_changed', 'The scoped Safari tab is showing a different page');
  }
  return { safari, target, tab: target.currentTab };
}

// AppKit measures y upward from the main screen's bottom-left; AppleScript measures it downward from its top-left.
function screenBounds(screen, mainHeight) {
  const frame = screen.visibleFrame;
  return {
    x: Math.round(frame.origin.x),
    y: Math.round(mainHeight - (frame.origin.y + frame.size.height)),
    width: Math.round(frame.size.width),
    height: Math.round(frame.size.height),
  };
}

function displays() {
  const screens = ObjC.unwrap($.NSScreen.screens);
  const mainHeight = screens.length ? screens[0].frame.size.height : 0;
  return screens.map((screen, index) => ({ display: index, main: index === 0, ...screenBounds(screen, mainHeight) }));
}

function boundsFor(request) {
  if (Array.isArray(request.bounds)) {
    const [x, y, width, height] = request.bounds;
    if (![x, y, width, height].every((value) => typeof value === 'number' && isFinite(value))) {
      throw fail('bad_request', 'bounds must be four finite numbers');
    }
    if (width <= 0 || height <= 0) throw fail('bad_request', 'bounds must have a positive size');
    return { x, y, width, height };
  }
  if (request.display === null || request.display === undefined) return null;
  const available = displays();
  const chosen = available[request.display];
  if (!chosen) throw fail('bad_request', `No display ${request.display}; ${available.length} attached`);
  const { x, y, width, height } = chosen;
  return { x, y, width, height };
}

// A window that is closing still appears in the element list but stops answering. It is not a usable target.
function readWindow(target) {
  try {
    const tabs = target.tabs();
    const tab = target.currentTab();
    if (!tabs || !tab) return null;
    const placement = target.bounds();
    return {
      window_id: target.id(),
      tabs: tabs.length,
      tab_index: tab.index(),
      bounds: [placement.x, placement.y, placement.width, placement.height],
      tab,
    };
  } catch (error) {
    return null;
  }
}

function tabFacts(target) {
  return {
    window_id: target.id(),
    tab_index: target.currentTab.index(),
    tabs: target.tabs.length,
    url: target.currentTab.url() || '',
    title: target.currentTab.name() || '',
  };
}

function runPageCode(safari, tab, code) {
  let result;
  try {
    result = safari.doJavaScript(code, { in: tab });
  } catch (error) {
    throw fail('javascript_failed', String(error && error.message ? error.message : error));
  }
  if (typeof result !== 'string') throw fail('bad_result', 'The page did not return a JSON string');
  if (result.length > MAX_EVAL_RESULT) throw fail('bad_result', 'The page result exceeded the size limit');
  return result;
}

function evaluate(request) {
  if (!scripts.page || !scripts.snapshot) throw fail('bad_request', 'Install the page scripts first');
  if (typeof request.payload !== 'string' || !request.payload) throw fail('bad_request', 'eval needs a payload');
  // The caller's payload is already JSON. It becomes one argument, never part of the program's structure.
  const code = `(${scripts.page})(${request.payload}, () => (${scripts.snapshot}))`;

  // Binding a document or mutating one is checked against Safari itself before the code is delivered.
  if (request.verify === true) {
    const { safari, target, tab } = scopedTab(request.scope);
    if (request.scope.raise === true) bringForward(safari, target);
    return { result: runPageCode(safari, tab, code) };
  }

  // A read pays for one guard event: the page epoch proves the document, this proves the user has not
  // reclaimed the window or switched away from the tab that was handed over.
  const scope = request.scope;
  if (!scope || typeof scope.window_id !== 'number') throw fail('bad_request', 'A scope needs a window_id');
  const safari = safariApp(false);
  const target = safari.windows.byId(scope.window_id);
  let index = null;
  if (ownsWindow(scope)) {
    index = ownedTabIndex(target, scope);
  } else {
    try {
      if (scope.mode === 'dedicated' && target.tabs.length !== 1) {
        throw fail('scope_changed', `The dedicated Safari window now holds ${target.tabs.length} tabs`);
      }
      if (scope.mode !== 'dedicated') index = target.currentTab.index();
    } catch (error) {
      if (error && error.bridgeCode === 'scope_changed') throw error;
      throw fail('window_gone', 'The scoped Safari window no longer answers');
    }
  }
  if (index !== null && typeof scope.tab_index === 'number' && index !== scope.tab_index) {
    throw fail('scope_changed', 'A different tab is now current in the scoped Safari window');
  }
  // A drag is located with a read, then delivered with the real mouse: its window must be in front.
  if (scope.raise === true) bringForward(safari, target);
  try {
    return { result: runPageCode(safari, target.currentTab, code) };
  } catch (error) {
    scopedTab(scope); // Turn an unclear failure into an accurate scope verdict when one exists.
    throw error;
  }
}

// An action happens where the user can see it: its window goes in front of Safari's others and Safari
// in front of other apps, each only when it is not there already. Visibility is a courtesy that must
// never fail the action itself.
function bringForward(safari, target) {
  try {
    if (safari.windows[0].id() !== target.id()) target.index = 1;
    if (!safari.frontmost()) safari.activate();
  } catch (error) {
    // The action still goes ahead.
  }
}

// A JXA nil is a truthy wrapper function, so a plain truthiness test lets it through.
function isNil(value) {
  return value === null || value === undefined || (typeof value.isNil === 'function' && value.isNil());
}

// The app that holds the keyboard, so `open` can hand it back, or null when there is none to find.
// frontmostApplication can be nil while an app is plainly in use (seen on macOS 27, where
// LaunchServices reports no front app at all, and from a Background launchd session). Fall back to
// the app that owns the menu bar, which is the one the person is working in.
function keyboardOwner() {
  const workspace = $.NSWorkspace.sharedWorkspace;
  for (const application of [workspace.frontmostApplication, workspace.menuBarOwningApplication]) {
    if (!isNil(application)) return application;
  }
  return null;
}

// Handing focus back is a courtesy. The window is already open and placed, so failing to restore
// focus must never fail the open.
function restoreFocus(prior) {
  if (isNil(prior)) return;
  try {
    prior.activateWithOptions(0);
  } catch (error) {
    // Keep the window; the agent can still drive it.
  }
}

function openWindow(request) {
  if (typeof request.url !== 'string' || !request.url) throw fail('bad_request', 'open needs a url');
  const safari = safariApp(request.allow_launch !== false);
  const bounds = boundsFor(request);
  const before = new Set(windowIds(safari));
  const prior = request.restore_focus === false ? null : keyboardOwner();

  safari.documents.push(safari.Document({ url: request.url }));

  let opened = null;
  const deadline = Date.now() + NEW_WINDOW_SECONDS * 1000;
  while (opened === null && Date.now() < deadline) {
    for (const id of windowIds(safari)) {
      if (!before.has(id)) {
        opened = id;
        break;
      }
    }
    if (opened === null) sleep(POLL_SECONDS);
  }
  if (opened === null) throw fail('open_failed', 'Safari did not report a new window');

  const target = windowById(safari, opened);
  try {
    return settleWindow(safari, target, request, bounds, prior);
  } catch (error) {
    // No session learns this window's id until open returns, so nothing else could ever close it.
    discardWindow(target, prior);
    throw error;
  }
}

// Place a window open just created, give the keyboard back, and wait for its page.
function settleWindow(safari, target, request, bounds, prior) {
  if (bounds) target.bounds = bounds;
  // Give the keyboard back before waiting for the page; the agent window stays where it was put.
  restoreFocus(prior);

  const requested = request.load_timeout;
  const timeout = typeof requested === 'number' && requested > 0 ? requested : 15;
  const loadDeadline = Date.now() + timeout * 1000;
  // A new window starts at about:blank, which is already readyState 'complete'. Waiting on
  // readiness alone therefore returns the blank document whenever the real page is slower than the
  // first poll. The tab's url is no help either: Safari updates it before the document is replaced,
  // so the two facts must be read from inside the same document to avoid racing each other.
  const wantsBlank = request.url === 'about:blank';
  const probe = wantsBlank
    ? "document.readyState === 'complete'"
    : "document.readyState === 'complete' && location.href !== 'about:blank'";
  let ready = false;
  while (!ready && Date.now() < loadDeadline) {
    try {
      ready = safari.doJavaScript(probe, { in: target.currentTab() }) === true;
    } catch (error) {
      throw fail('javascript_failed', String(error && error.message ? error.message : error));
    }
    if (!ready) sleep(POLL_SECONDS);
  }
  const placement = target.bounds();
  return {
    ...tabFacts(target),
    ready,
    bounds: [placement.x, placement.y, placement.width, placement.height],
  };
}

// Close a window open created but could not hand over, unless it has gained tabs since, which means
// someone is using it. Best effort only: the failure that led here is the one worth reporting.
function discardWindow(target, prior) {
  try {
    if (target.tabs.length === 1) target.close();
  } catch (error) {
    // Already gone, or Safari stopped answering.
  }
  try {
    restoreFocus(prior); // Opening the window made Safari frontmost.
  } catch (error) {
    // Focus is a courtesy; the window was what mattered.
  }
}

function handle(request) {
  switch (request.op) {
    case 'ping': {
      const instances = safariInstances();
      return {
        pid: $.NSProcessInfo.processInfo.processIdentifier,
        safari_running: instances.length > 0,
        // More than one Safari process makes window ids ambiguous, so the caller decides whether to proceed.
        safari_instances: instances.length,
      };
    }
    case 'scripts': {
      if (typeof request.page !== 'string' || typeof request.snapshot !== 'string') {
        throw fail('bad_request', 'scripts needs page and snapshot sources');
      }
      scripts.page = request.page;
      scripts.snapshot = request.snapshot;
      return { installed: true };
    }
    case 'displays':
      return { displays: displays() };
    case 'windows': {
      const safari = safariApp(false);
      const available = displays();
      const listed = [];
      for (const target of safari.windows()) {
        const facts = readWindow(target);
        if (!facts) continue;
        const [x, y, width, height] = facts.bounds;
        const centerX = x + width / 2;
        const centerY = y + height / 2;
        const display = available.findIndex(
          (screen) =>
            centerX >= screen.x &&
            centerX < screen.x + screen.width &&
            centerY >= screen.y &&
            centerY < screen.y + screen.height
        );
        const described = {
          window_id: facts.window_id,
          tabs: facts.tabs,
          tab_index: facts.tab_index,
          display: display < 0 ? null : display,
          bounds: facts.bounds,
        };
        // Titles and URLs identify a tab to its owner, so they are opt-in and never implied.
        listed.push(
          request.titles === true
            ? { ...described, url: facts.tab.url() || '', title: facts.tab.name() || '' }
            : described
        );
      }
      return { windows: listed };
    }
    case 'open':
      return openWindow(request);
    case 'open_tab':
      return openTab(request);
    // Close the tab a tab session opened, and nothing else: the window, its other tabs and the page
    // the other session drives stay. The session has just proved the tab is still its document.
    case 'close_tab': {
      if (request.owned !== true || !request.scope || request.scope.mode !== 'tab') {
        throw fail('bad_request', 'Refusing to close a tab this bridge does not own');
      }
      const { target } = scopedTab(request.scope);
      if (target.tabs.length < 2) throw fail('scope_changed', 'The tab is the last in its window; leaving it open');
      target.currentTab().close();
      return { closed: request.scope.tab_index };
    }
    // Prove the scope still holds, and say which window it is, without touching the page.
    case 'check': {
      const { target } = scopedTab(request.scope);
      return tabFacts(target);
    }
    case 'attach': {
      const { target } = scopedTab({ window_id: request.window_id, mode: 'attach', url: request.url });
      return tabFacts(target);
    }
    case 'bounds': {
      const safari = safariApp(false);
      const target = windowById(safari, request.window_id);
      const bounds = boundsFor(request);
      if (!bounds) throw fail('bad_request', 'bounds needs a display or explicit bounds');
      target.bounds = bounds;
      const placement = target.bounds();
      return { bounds: [placement.x, placement.y, placement.width, placement.height] };
    }
    case 'eval':
      return evaluate(request);
    case 'close': {
      // Only a window this bridge opened may be closed, and only when the caller still owns it.
      if (request.owned !== true) throw fail('bad_request', 'Refusing to close a window this bridge does not own');
      const safari = safariApp(false);
      const target = windowById(safari, request.window_id);
      const facts = readWindow(target);
      if (!facts) return { closed: null };
      if (facts.tabs !== 1) throw fail('scope_changed', 'The owned window gained tabs; leaving it open');
      target.close();
      return { closed: request.window_id };
    }
    default:
      throw fail('bad_request', `Unknown operation ${request.op}`);
  }
}

function run() {
  let buffer = '';
  for (;;) {
    const data = stdinHandle.availableData;
    if (!data || data.length === 0) return;
    buffer += ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding));
    let newline;
    while ((newline = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, newline);
      buffer = buffer.slice(newline + 1);
      if (!line.trim()) continue;
      let request = null;
      try {
        request = JSON.parse(line);
      } catch (error) {
        writeLine({ id: null, ok: false, code: 'bad_request', error: 'Request was not valid JSON' });
        continue;
      }
      if (request.op === 'exit') {
        writeLine({ id: request.id ?? null, ok: true, value: { exiting: true } });
        return;
      }
      try {
        writeLine({ id: request.id ?? null, ok: true, value: handle(request) });
      } catch (error) {
        writeLine({
          id: request.id ?? null,
          ok: false,
          code: error && error.bridgeCode ? error.bridgeCode : 'bridge_error',
          error: String(error && error.message ? error.message : error),
        });
      }
    }
  }
}
