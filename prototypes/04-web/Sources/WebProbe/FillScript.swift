// JavaScript that runs in Leyline's own content world, never in the page's.
// The page cannot see these functions, the focused-element record or the
// message handler. It can still read any value that is put into its fields.

enum FillJS {
    /// Injected into every frame. Records the focused field, reports focus
    /// and submissions to the app, and blocks a submission to another origin
    /// after Leyline has filled a password in this frame.
    static let agent = """
    (() => {
      const w = window;
      const post = (m) => w.webkit.messageHandlers.leyline.postMessage(m);
      const resolve = (u) => new URL(u, document.baseURI);
      w.__leylineRecipe = (f, b) => ({
        action: resolve(f.getAttribute('action') || document.URL).href,
        method: (f.method || 'get').toLowerCase(),
        fields: [...f.elements].map(e => [e.tagName.toLowerCase(), e.type || '', e.name || '', e.id || ''].join(':')),
        button: b ? { index: [...f.elements].indexOf(b), name: b.name || '', value: b.value || '',
                      text: (b.textContent || '').trim() } : null,
        user: ([...f.elements].find(e => e.autocomplete === 'username' ||
               (e.type === 'text' && /user|login|email/i.test(e.name + e.id))) || {}).name || '',
        pw: ([...f.elements].find(e => e.type === 'password') || {}).name || ''
      });
      document.addEventListener('focusin', (e) => {
        const el = e.target;
        w.__leylineFocused = el;
        post({ type: 'focus', tag: (el.tagName || '').toLowerCase(), inputType: el.type || '' });
      }, true);
      document.addEventListener('submit', (e) => {
        const f = e.target;
        const b = e.submitter;
        const fa = b && b.getAttribute && b.getAttribute('formaction');
        const target = resolve(fa !== null && fa !== undefined && fa !== false ? fa : (f.getAttribute('action') || document.URL));
        if (w.__leylineGuard && target.origin !== location.origin) {
          e.preventDefault();
          e.stopImmediatePropagation();
          post({ type: 'blocked', target: target.origin });
          return;
        }
        post({ type: 'submit', path: location.pathname, recipe: w.__leylineRecipe(f, b) });
      }, true);
      post({ type: 'hello' });
    })();
    """

    /// Shared helpers, put in front of each call.
    static let lib = """
    const visible = (el) => {
      if (!el || !el.isConnected || el.type === 'hidden' || el.disabled || el.readOnly) return false;
      const s = getComputedStyle(el);
      if (s.display === 'none' || s.visibility !== 'visible' || Number(s.opacity) === 0) return false;
      const r = el.getBoundingClientRect();
      return r.width >= 4 && r.height >= 4 && el.getClientRects().length > 0;
    };
    const textTypes = ['text', 'email'];
    const resolve = (u) => new URL(u, document.baseURI);
    const targets = (f) => {
      const t = [resolve(f.getAttribute('action') || document.URL)];
      for (const b of f.querySelectorAll('button, input[type=submit], input[type=image]')) {
        if (b.type !== 'submit' && b.type !== 'image') continue;
        const fa = b.getAttribute('formaction');
        if (fa !== null) t.push(resolve(fa));
      }
      return t;
    };
    const analyse = () => {
      const pws = [...document.querySelectorAll('input[type=password]')];
      const vis = pws.filter(visible);
      if (vis.length > 1) return { status: 'unclear', reason: vis.length + ' visible password fields' };
      if (vis.length === 0 && pws.length > 0) return { status: 'unclear', reason: 'the password field is not visible' };
      let form, pw = null, user = null;
      if (vis.length === 1) {
        pw = vis[0];
        form = pw.form;
        if (!form) return { status: 'unclear', reason: 'the password field is outside a form' };
        const u = [...form.elements].filter(e => e instanceof HTMLInputElement &&
          textTypes.includes(e.type) && visible(e) &&
          (e.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING));
        if (u.length > 1) return { status: 'unclear', reason: 'several user name fields' };
        user = u[0] || null;
      } else {
        const c = [...document.querySelectorAll('input')].filter(e => textTypes.includes(e.type) &&
          visible(e) && e.form && (e.autocomplete === 'username' || /user|login|email/i.test(e.name + e.id)));
        if (c.length === 0) return { status: 'none', reason: 'no login fields' };
        if (c.length > 1) return { status: 'unclear', reason: 'several user name fields' };
        user = c[0];
        form = user.form;
      }
      for (const t of targets(form)) {
        if (t.origin !== location.origin) return { status: 'refused', reason: 'the form submits to ' + t.origin };
      }
      return { status: 'clear', reason: '', user, pw, form };
    };
    const setValue = (el, v) => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, v);
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    };
    """

    static let analyse = lib + """
    const a = analyse();
    return { status: a.status, reason: a.reason, hasUser: !!a.user, hasPassword: !!a.pw,
             origin: location.origin, top: window.top === window };
    """

    /// Arguments: expected, username, password, fillUser, fillPassword, waitMs.
    static let autoFill = lib + """
    if (window.top !== window) return { status: 'refused', reason: 'not the top-level page' };
    const deadline = Date.now() + waitMs;
    let a = analyse();
    while (a.status === 'none' && Date.now() < deadline) {
      await new Promise(r => setTimeout(r, 100));
      a = analyse();
    }
    if (location.origin !== expected) return { status: 'refused', reason: 'the origin is now ' + location.origin };
    if (a.status !== 'clear') return { status: a.status, reason: a.reason };
    if (a.pw && !fillPassword) return { status: 'refused', reason: 'a password was already filled on this connection' };
    const done = [];
    if (a.user && fillUser) { setValue(a.user, username); done.push('user name'); }
    if (a.pw) { setValue(a.pw, password); done.push('password'); window.__leylineGuard = true; }
    return { status: 'filled', reason: done.join(' and ') };
    """

    /// Arguments: expected, username, password, fillPassword.
    static let fillHere = lib + """
    const el = window.__leylineFocused;
    if (!el || !el.isConnected || document.activeElement !== el) return { status: 'refused', reason: 'focus moved' };
    if (location.origin !== expected) return { status: 'refused', reason: 'the origin is ' + location.origin };
    if (!(el instanceof HTMLInputElement)) return { status: 'refused', reason: 'not a text field: ' + el.tagName };
    if (!visible(el)) return { status: 'refused', reason: 'the field is not visible' };
    if (el.form) for (const t of targets(el.form)) {
      if (t.origin !== location.origin) return { status: 'refused', reason: 'the form submits to ' + t.origin };
    }
    if (el.type === 'password') {
      if (!fillPassword) return { status: 'refused', reason: 'a password was already filled on this connection' };
      setValue(el, password); window.__leylineGuard = true;
      return { status: 'filled', reason: 'password' };
    }
    if (textTypes.includes(el.type)) { setValue(el, username); return { status: 'filled', reason: 'user name' }; }
    return { status: 'refused', reason: 'field type ' + el.type };
    """

    /// Arguments: id. Focuses a field in this frame, as a click would.
    static let focus = """
    const el = document.getElementById(id);
    if (!el) return false;
    el.focus();
    return document.activeElement === el;
    """

    /// Arguments: expected, recipe, username, password, waitMs.
    static let replay = lib + """
    const sig = (f) => JSON.stringify([resolve(f.getAttribute('action') || document.URL).href,
      (f.method || 'get').toLowerCase(),
      [...f.elements].map(e => [e.tagName.toLowerCase(), e.type || '', e.name || '', e.id || ''].join(':'))]);
    const want = JSON.stringify([recipe.action, recipe.method, recipe.fields]);
    const deadline = Date.now() + waitMs;
    let forms = [];
    while (true) {
      if (location.origin !== expected) return { status: 'stopped', reason: 'the origin is ' + location.origin };
      forms = [...document.forms].filter(f => sig(f) === want);
      if (forms.length === 1) break;
      if (forms.length > 1) return { status: 'stopped', reason: 'several forms match' };
      if (Date.now() > deadline) {
        const pw = document.querySelector('input[type=password]');
        return { status: 'stopped', reason: pw ? 'the form has changed' : 'no login form in time' };
      }
      await new Promise(r => setTimeout(r, 100));
    }
    const f = forms[0];
    if ([...document.forms].filter(x => x.querySelector('input[type=password]')).length !== 1)
      return { status: 'stopped', reason: 'several login forms' };
    for (const t of targets(f)) if (t.origin !== location.origin) return { status: 'stopped', reason: 'the form submits to ' + t.origin };
    const u = recipe.user ? f.elements.namedItem(recipe.user) : null;
    const p = f.elements.namedItem(recipe.pw);
    if (!p || p.type !== 'password' || !visible(p) || (recipe.user && (!u || !visible(u))))
      return { status: 'stopped', reason: 'the fields are not visible' };
    const b = recipe.button ? f.elements[recipe.button.index] : null;
    if (recipe.button && (!b || b.name !== recipe.button.name || b.value !== recipe.button.value ||
        (b.textContent || '').trim() !== recipe.button.text || !visible(b)))
      return { status: 'stopped', reason: 'the button has changed' };
    if (u) setValue(u, username);
    setValue(p, password);
    window.__leylineGuard = true;
    f.requestSubmit(b || undefined);
    return { status: 'submitted', reason: '' };
    """

    /// Whether any password field in this frame still has a value. It does not
    /// need the password, so the new page never receives it from Leyline.
    static let holds = "return [...document.querySelectorAll('input[type=password]')].some(e => e.value !== '');"
}
