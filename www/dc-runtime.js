// Copyright (c) 2026 Kapybawara. Toate drepturile rezervate.
// Ruleaza paginile site-ului BLOW (format Design Component) direct in browser, fara alte programe.
(function () {
  const h = React.createElement;
  const HOLE = /\{\{\s*([^}]+?)\s*\}\}/g;
  const WHOLE = /^\s*\{\{\s*([^}]+?)\s*\}\}\s*$/;
  const ATTR = {
    class: 'className', for: 'htmlFor', tabindex: 'tabIndex', readonly: 'readOnly', maxlength: 'maxLength',
    autocomplete: 'autoComplete', colspan: 'colSpan', rowspan: 'rowSpan', viewbox: 'viewBox',
    preserveaspectratio: 'preserveAspectRatio', crossorigin: 'crossOrigin', playsinline: 'playsInline',
    autoplay: 'autoPlay', srcset: 'srcSet', novalidate: 'noValidate',
  };

  function lookup(scope, path) {
    path = path.trim();
    if (path === 'true') return true;
    if (path === 'false') return false;
    if (path === 'null') return null;
    if (/^-?\d+(\.\d+)?$/.test(path)) return Number(path);
    if (/^'.*'$/.test(path) || /^".*"$/.test(path)) return path.slice(1, -1);
    let cur = scope;
    for (const key of path.split('.')) {
      if (cur == null) return undefined;
      cur = cur[key];
    }
    return cur;
  }

  function interp(text, scope) {
    const whole = text.match(WHOLE);
    if (whole) return lookup(scope, whole[1]);
    return text.replace(HOLE, (_, p) => {
      const v = lookup(scope, p);
      return v == null ? '' : String(v);
    });
  }

  function styleObject(text) {
    const out = {};
    String(text || '').split(';').forEach((decl) => {
      const i = decl.indexOf(':');
      if (i < 0) return;
      const name = decl.slice(0, i).trim();
      const value = decl.slice(i + 1).trim();
      if (!name) return;
      const key = name.startsWith('--') ? name : name.replace(/-([a-z])/g, (_, c) => c.toUpperCase());
      out[key] = value;
    });
    return out;
  }

  function eventName(name) {
    const rest = name.slice(2);
    return 'on' + rest.charAt(0).toUpperCase() + rest.slice(1);
  }

  function children(nodes, scope) {
    const out = [];
    nodes.forEach((node, index) => {
      const el = render(node, scope, index);
      if (el === null || el === undefined || el === false) return;
      if (Array.isArray(el)) out.push(...el); else out.push(el);
    });
    return out;
  }

  function render(node, scope, key) {
    if (node.nodeType === 3) {
      const text = node.nodeValue;
      if (!text.trim() && text.includes('\n')) return null;
      return interp(text, scope);
    }
    if (node.nodeType !== 1) return null;
    const tag = node.localName;
    const kids = Array.from(node.childNodes);

    if (tag === 'sc-if') {
      const v = interp(node.getAttribute('value') || '', scope);
      return v ? h(React.Fragment, { key }, ...children(kids, scope)) : null;
    }
    if (tag === 'sc-for') {
      const list = interp(node.getAttribute('list') || '', scope);
      const as = node.getAttribute('as') || 'item';
      if (!Array.isArray(list)) return null;
      return list.map((item, i) => {
        const inner = Object.create(scope);
        inner[as] = item;
        inner.$index = i;
        return h(React.Fragment, { key: `${key}-${i}` }, ...children(kids, inner));
      });
    }

    const props = { key };
    for (const attr of Array.from(node.attributes)) {
      let name = attr.name;
      if (name.startsWith('hint-')) continue;
      const lower = name.toLowerCase();
      let value = interp(attr.value, scope);
      if (lower.startsWith('on') && lower.length > 2) {
        if (typeof value === 'function') props[eventName(lower)] = value;
        continue;
      }
      if (lower === 'style') { props.style = styleObject(value); continue; }
      if (lower === 'checked' || lower === 'disabled' || lower === 'selected') {
        props[lower] = value === true || value === '' || value === 'true' || value === lower;
        continue;
      }
      if (lower === 'value' && (tag === 'input' || tag === 'select' || tag === 'textarea')) {
        props.value = value == null ? '' : value;
        if (!node.hasAttribute('onchange') && !node.hasAttribute('onChange')) props.readOnly = true;
        continue;
      }
      name = ATTR[lower] || name;
      props[name] = value == null ? undefined : value;
    }
    if ((tag === 'input' || tag === 'select' || tag === 'textarea') && props.value !== undefined && props.onChange) delete props.readOnly;
    if (tag === 'select' && props.value !== undefined) {
      return h(tag, props, ...children(kids, scope));
    }
    if (tag === 'textarea') return h(tag, props);
    const voids = ['input', 'img', 'br', 'hr', 'meta', 'link', 'source'];
    if (voids.includes(tag)) return h(tag, props);
    return h(tag, props, ...children(kids, scope));
  }

  window.BlowDC = {
    mount(templateId, logicSource, rootId) {
      const template = document.getElementById(templateId).content;
      const nodes = Array.from(template.childNodes);
      class DCLogic extends React.Component {
        constructor(props) { super(props); if (!this.state) this.state = {}; }
        render() {
          const vals = typeof this.renderVals === 'function' ? this.renderVals() : {};
          return h(React.Fragment, null, ...children(nodes, vals || {}));
        }
      }
      // eslint-disable-next-line no-new-func
      const Component = new Function('DCLogic', `${logicSource}\nreturn Component;`)(DCLogic);
      ReactDOM.createRoot(document.getElementById(rootId)).render(h(Component, {}));
    },
  };
})();
