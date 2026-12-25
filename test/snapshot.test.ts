import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

// snapshot.js runs in Safari; this tiny DOM has just enough of the browser to exercise its listing
// rules without a browser. It is not a general DOM, only the parts the snapshot touches.

type Attrs = Record<string, string>;

class FakeNode {
  nodeType: number;
  parentNode: FakeNode | null = null;
  ownerDocument: FakeDocument;
  childNodes: FakeNode[] = [];
  constructor(nodeType: number, doc: FakeDocument) {
    this.nodeType = nodeType;
    this.ownerDocument = doc;
  }
  get parentElement(): FakeElement | null {
    return this.parentNode instanceof FakeElement ? this.parentNode : null;
  }
  get textContent(): string {
    return "";
  }
}

class FakeText extends FakeNode {
  text: string;
  constructor(text: string, doc: FakeDocument) {
    super(3, doc);
    this.text = text;
  }
  get textContent() {
    return this.text;
  }
}

class FakeElement extends FakeNode {
  tagName: string;
  attrs: Attrs = {};
  shadowRoot: FakeShadowRoot | null = null;
  labels: FakeElement[] = [];
  style: { display: string } = { display: "block" };
  hidden = false;
  transparent = false;
  disabled = false;
  checked = false;
  value = "";
  type = "";
  multiple = false;
  isContentEditable = false;
  tabIndex = 0;
  rect = { x: 10, y: 10, width: 100, height: 20 };

  constructor(tag: string, doc: FakeDocument) {
    super(1, doc);
    this.tagName = tag.toUpperCase();
  }

  get isConnected() {
    return true;
  }

  getAttribute(name: string): string | null {
    if (name === "id") return this.attrs.id ?? null;
    return Object.prototype.hasOwnProperty.call(this.attrs, name) ? this.attrs[name] : null;
  }

  setAttribute(name: string, value: string) {
    this.attrs[name] = value;
    if (name === "role") this.attrs.role = value;
    if (name === "aria-checked") this.attrs["aria-checked"] = value;
    if (name === "aria-disabled") this.attrs["aria-disabled"] = value;
    if (name === "disabled") this.disabled = true;
    if (name === "multiple") this.multiple = true;
    if (name === "accept") this.attrs.accept = value;
  }

  append(...nodes: (FakeElement | FakeText)[]) {
    for (const node of nodes) {
      node.parentNode = this;
      this.childNodes.push(node);
    }
    return this;
  }

  get textContent(): string {
    return this.childNodes.map((node) => node.textContent).join("");
  }

  get innerText() {
    return this.textContent;
  }

  get children(): FakeElement[] {
    return this.childNodes.filter((node): node is FakeElement => node instanceof FakeElement);
  }

  matches(selector: string): boolean {
    return selector.split(",").some((part) => matchSimple(this, part.trim()));
  }

  closest(selector: string): FakeElement | null {
    let node: FakeElement | null = this;
    while (node) {
      if (node.matches(selector)) return node;
      node = node.parentElement ?? (node.parentNode instanceof FakeShadowRoot ? node.parentNode.host : null);
    }
    return null;
  }

  querySelectorAll(selector: string): FakeElement[] {
    const found: FakeElement[] = [];
    const walk = (node: FakeNode) => {
      for (const child of node.childNodes) {
        if (child instanceof FakeElement) {
          if (child.matches(selector)) found.push(child);
          walk(child);
          if (child.shadowRoot) walk(child.shadowRoot);
        }
      }
    };
    walk(this);
    return found;
  }

  getBoundingClientRect() {
    return { ...this.rect, left: this.rect.x, top: this.rect.y, right: this.rect.x + this.rect.width, bottom: this.rect.y + this.rect.height };
  }

  checkVisibility({ checkOpacity = false } = {}): boolean {
    if (this.hidden || this.style.display === "none") return false;
    for (let node: FakeElement | null = this; checkOpacity && node; node = node.parentElement) if (node.transparent) return false;
    return true;
  }

  getRootNode(): FakeNode {
    let node: FakeNode = this;
    while (node.parentNode) node = node.parentNode;
    return node;
  }
}

class FakeShadowRoot extends FakeNode {
  host: FakeElement;
  constructor(host: FakeElement, doc: FakeDocument) {
    super(11, doc);
    this.host = host;
  }
  append(...nodes: (FakeElement | FakeText)[]) {
    for (const node of nodes) {
      node.parentNode = this;
      this.childNodes.push(node);
    }
    return this;
  }
  get isConnected() {
    return true;
  }
  querySelectorAll(selector: string): FakeElement[] {
    const found: FakeElement[] = [];
    const walk = (node: FakeNode) => {
      for (const child of node.childNodes) {
        if (child instanceof FakeElement) {
          if (child.matches(selector)) found.push(child);
          walk(child);
        }
      }
    };
    walk(this);
    return found;
  }
}

function matchSimple(element: FakeElement, selector: string): boolean {
  if (selector === ":disabled") {
    let node: FakeElement | null = element;
    while (node) {
      if (node.disabled) return true;
      node = node.parentElement;
    }
    return false;
  }
  if (selector.includes(':not([contenteditable="false"])')) {
    return element.getAttribute("contenteditable") !== null && element.getAttribute("contenteditable") !== "false";
  }
  const match = /^([a-zA-Z0-9-]*)(.*)$/.exec(selector);
  if (!match) return false;
  const tag = match[1].toUpperCase();
  if (tag && element.tagName !== tag) return false;
  const rest = match[2];
  for (const attr of rest.matchAll(/\[([^\]=]+)(?:="([^"]*)")?\]/g)) {
    const [, name, value] = attr;
    const actual = element.getAttribute(name);
    if (value === undefined) {
      if (actual === null) return false;
    } else if (actual !== value) return false;
  }
  return true;
}

class FakeDocument extends FakeNode {
  body: FakeElement;
  documentElement = { scrollHeight: 2000 };
  defaultView: Record<string, unknown> = {};
  constructor() {
    super(9, null as unknown as FakeDocument);
    this.ownerDocument = this;
    this.body = new FakeElement("body", this);
    this.body.parentNode = this;
  }
  createElement(tag: string) {
    return new FakeElement(tag, this);
  }
  text(value: string) {
    return new FakeText(value, this);
  }
  querySelectorAll(selector: string): FakeElement[] {
    const found: FakeElement[] = [];
    const walk = (node: FakeNode) => {
      for (const child of node.childNodes) {
        if (child instanceof FakeElement) {
          if (child.matches(selector)) found.push(child);
          walk(child);
          if (child.shadowRoot) walk(child.shadowRoot);
        }
      }
    };
    walk(this);
    return found;
  }
  getElementById(id: string): FakeElement | null {
    return this.querySelectorAll("*").find((element) => element.getAttribute("id") === id) ?? null;
  }
  createRange() {
    let rect = { x: 0, y: 0, width: 0, height: 0 };
    return {
      selectNodeContents(node: FakeNode) {
        const element = node.parentElement;
        rect = element ? element.getBoundingClientRect() : rect;
      },
      getBoundingClientRect() {
        return { ...rect, left: rect.x, top: rect.y, right: rect.x + rect.width, bottom: rect.y + rect.height };
      },
    };
  }
}

const SNAPSHOT = readFileSync(new URL("../lib/wrangle/js/snapshot.js", import.meta.url), "utf8");

function runSnapshot(doc: FakeDocument, cache?: Record<string, unknown>) {
  const sandbox: Record<string, unknown> = {
    document: doc,
    performance: { timeOrigin: 1 },
    location: { href: "https://fixture.test/", origin: "https://fixture.test", pathname: "/" },
    innerWidth: 1000,
    innerHeight: 800,
    outerWidth: 1000,
    outerHeight: 800,
    scrollX: 0,
    scrollY: 0,
    getComputedStyle: (element: FakeElement) => ({ display: element.style.display }),
    console,
    ...(cache ? { __wrangle: cache } : {}),
  };
  sandbox.window = sandbox;
  vm.createContext(sandbox);
  return vm.runInContext(SNAPSHOT, sandbox);
}

function radio(doc: FakeDocument, tag: string, text: string, attrs: Attrs = {}) {
  const element = new FakeElement(tag, doc);
  for (const [key, value] of Object.entries(attrs)) element.setAttribute(key, value);
  if (text) element.append(doc.text(text));
  return element;
}

test("radio and checkbox listings show their state in words, never the form value on", () => {
  const doc = new FakeDocument();
  const privateRadio = radio(doc, "input", "", { type: "radio", role: "radio" });
  privateRadio.type = "radio";
  privateRadio.value = "on";
  const unlisted = radio(doc, "input", "", { type: "radio", role: "radio" });
  unlisted.type = "radio";
  unlisted.value = "on";
  unlisted.checked = true;
  for (const [element, label] of [[privateRadio, "Private"], [unlisted, "Unlisted"]] as const) {
    const caption = radio(doc, "label", label);
    element.labels = [caption];
    doc.body.append(caption, element);
  }
  const box = radio(doc, "input", "", { type: "checkbox" });
  box.type = "checkbox";
  box.value = "on";
  box.checked = false;
  const boxLabel = radio(doc, "label", "Non-stop only");
  box.labels = [boxLabel];
  doc.body.append(boxLabel, box);

  const state = runSnapshot(doc) as { actions: Array<Record<string, unknown>> };
  const radios = state.actions.filter((action) => action.kind === "click" && action.role === "radio");
  assert.deepEqual(Array.from(radios, (action) => action.label), ["Private [not selected]", "Unlisted [selected]"]);
  assert.deepEqual(Array.from(radios, (action) => action.checked), ["false", "true"]);
  for (const action of state.actions) assert.notEqual(action.value, "on");
  const checkbox = state.actions.find((action) => action.role === "checkbox");
  assert.equal(checkbox?.label, "Non-stop only [not checked]");
  assert.equal(checkbox?.checked, "false");
});

test("a transparent native checkbox over a drawn box is listed, unless what holds it is transparent too", () => {
  const listed = (transparentHolder: boolean, type: string) => {
    const doc = new FakeDocument();
    const holder = doc.createElement("div");
    holder.transparent = transparentHolder;
    const box = radio(doc, "input", "", { type });
    box.type = type;
    box.transparent = true;
    box.labels = [radio(doc, "label", "I accept the terms")];
    holder.append(box);
    doc.body.append(holder);
    const state = runSnapshot(doc) as { actions: Array<Record<string, unknown>> };
    return Array.from(state.actions, (action) => action.label).filter((label) => String(label).includes("terms"));
  };
  assert.deepEqual(listed(false, "checkbox"), ["I accept the terms [not checked]"]);
  assert.deepEqual(listed(false, "radio"), ["I accept the terms [not selected]"]);
  assert.deepEqual(listed(true, "checkbox"), []);
  assert.deepEqual(listed(false, "text"), []);
});

test("custom role radios in a shadow root show aria-checked, and unknown states show nothing", () => {
  const doc = new FakeDocument();
  const host = doc.createElement("tp-yt-paper-radio-group");
  doc.body.append(host);
  const shadow = new FakeShadowRoot(host, doc);
  host.shadowRoot = shadow;
  const choices = [
    radio(doc, "tp-yt-paper-radio-button", "Private", { role: "radio", value: "on", "aria-checked": "false" }),
    radio(doc, "tp-yt-paper-radio-button", "Unlisted", { role: "radio", value: "on", "aria-checked": "true" }),
    radio(doc, "tp-yt-paper-radio-button", "Public", { role: "radio", value: "on", "aria-checked": "false" }),
    radio(doc, "x-radio", "Unknown", { role: "radio", value: "on" }),
  ];
  for (const choice of choices) choice.value = "on";
  shadow.append(...choices);
  const mixed = radio(doc, "x-switch", "Mixed", { role: "switch", "aria-checked": "mixed" });
  const item = radio(doc, "x-menu-item", "Bold", { role: "menuitemcheckbox", "aria-checked": "true" });
  doc.body.append(mixed, item);

  const state = runSnapshot(doc) as { actions: Array<Record<string, unknown>> };
  const labels = state.actions.map((action) => action.label);
  assert.ok(labels.includes("Private [not selected]"));
  assert.ok(labels.includes("Unlisted [selected]"));
  assert.ok(labels.includes("Public [not selected]"));
  assert.ok(labels.includes("Unknown"));
  assert.ok(labels.includes("Mixed [mixed]"));
  assert.ok(labels.includes("Bold [checked]"));
  for (const action of state.actions) assert.notEqual(action.value, "on");

  // Clicking Unlisted makes Private and Unlisted change state; the snapshot reports both.
  choices[0].setAttribute("aria-checked", "true");
  choices[1].setAttribute("aria-checked", "false");
  const after = runSnapshot(doc) as { actions: Array<Record<string, unknown>> };
  const beforeLabels = state.actions.map((action) => action.label);
  const afterLabels = after.actions.map((action) => action.label);
  assert.ok(afterLabels.includes("Private [selected]"));
  assert.ok(afterLabels.includes("Unlisted [not selected]"));
  assert.notDeepEqual(afterLabels, beforeLabels);
});

test("file inputs are listed as upload actions, hidden ones included, disabled ones skipped", () => {
  const doc = new FakeDocument();
  const visible = doc.createElement("input");
  visible.type = "file";
  visible.setAttribute("accept", "video/*");
  const visibleLabel = radio(doc, "label", "Upload video");
  visible.labels = [visibleLabel];
  doc.body.append(visibleLabel, visible);

  const wrapper = doc.createElement("div");
  const hidden = doc.createElement("input");
  hidden.type = "file";
  hidden.style.display = "none";
  hidden.rect = { x: 0, y: 0, width: 0, height: 0 };
  const button = radio(doc, "button", "Choose cover");
  wrapper.append(hidden, button);
  doc.body.append(wrapper);

  const multiple = doc.createElement("input");
  multiple.type = "file";
  multiple.multiple = true;
  multiple.setAttribute("accept", ".pdf,image/*");
  multiple.setAttribute("aria-label", "Attach files");
  doc.body.append(multiple);

  const disabled = doc.createElement("input");
  disabled.type = "file";
  disabled.disabled = true;
  disabled.setAttribute("aria-label", "Disabled upload");
  doc.body.append(disabled);

  const host = doc.createElement("div");
  doc.body.append(host);
  const shadow = new FakeShadowRoot(host, doc);
  host.shadowRoot = shadow;
  const inner = doc.createElement("input");
  inner.type = "file";
  inner.setAttribute("aria-label", "Shadow upload");
  shadow.append(inner);

  const state = runSnapshot(doc) as { actions: Array<Record<string, unknown>>; guards: Record<string, unknown> };
  const uploads = state.actions.filter((action) => action.kind === "upload");
  const labels = uploads.map((action) => action.label);
  assert.ok(labels.includes("Upload video [accept: video/*]"));
  assert.ok(labels.includes("Choose cover"));
  assert.ok(labels.includes("Attach files [accept: .pdf,image/*] [multiple]"));
  assert.ok(labels.includes("Shadow upload"));
  assert.ok(!labels.includes("Disabled upload"));
  const attach = uploads.find((action) => action.label === "Attach files [accept: .pdf,image/*] [multiple]");
  assert.equal(attach?.multiple, true);
  assert.equal(attach?.accept, ".pdf,image/*");
  // A hidden file input still has a guard, or a stale check would call it gone.
  const hiddenUpload = uploads.find((action) => action.label === "Choose cover");
  assert.ok(hiddenUpload?.node !== undefined && state.guards[String(hiddenUpload.node)]);
});
