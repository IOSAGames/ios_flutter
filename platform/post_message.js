export const postMessageScript = `
(function () {
  window.iosapp = window.iosapp || {};
  window.iosapp.postMessage = function (name, params) {
    if (typeof name !== 'string' || !name.trim()) return;
    if (typeof params === 'string') {
      try { params = JSON.parse(params); } catch (_) { return; }
    }
    params = params || {};
    if (typeof params !== 'object' || Array.isArray(params)) return;
    const envelope = {body: {name, parameters: params}};
    if (name === 'openWindow' && typeof params.url === 'string') envelope.requestedURL = params.url;
    window.webkit.messageHandlers.iosapp.postMessage(envelope);
  };
})();
`;

const eventNames = new Map([
  ['completeregistration', 'fb_mobile_complete_registration'],
  ['addtowishlist', 'fb_mobile_add_to_wishlist'],
  ['addtocart', 'fb_mobile_add_to_cart'],
]);

export function handlePostMessage({ name, parameters }) {
  if (typeof name !== 'string' || !parameters ||
      typeof parameters !== 'object' || Array.isArray(parameters)) return {};
  if (name === 'openWindow') {
    return typeof parameters.url === 'string' && parameters.url
      ? { command: 'openURL', url: parameters.url } : {};
  }
  const action = name.trim().toLowerCase();
  const raw = parameters.value ?? 0;
  if (typeof raw !== 'number' && (typeof raw !== 'string' || !raw.trim())) return {};
  const value = Number(raw);
  const currency = typeof parameters.currency === 'string' ? parameters.currency : '';
  if (!action || !Number.isFinite(value) || (action === 'purchased' && !currency)) return {};
  return {
    command: action === 'purchased' ? 'logPurchase' : 'logEvent',
    name: eventNames.get(action) ?? action,
    value, currency,
  };
}
