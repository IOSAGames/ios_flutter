import { decryptPayload, encryptPayload } from './cipher.js';
import { handlePostMessage, postMessageScript } from './post_message.js';
import { webViewSettings } from './webview_settings.js';

const appAddress = 'http://99.83.141.176';
const appChannel = '146';
let userConfig;

function stringFields(text) {
  let value = text;
  try {
    for (let depth = 0; depth < 4 && typeof value === 'string'; depth++) {
      value = JSON.parse(value);
    }
  } catch {
    return {};
  }
  if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
  return Object.fromEntries(Object.entries(value).filter(([, v]) => typeof v === 'string'));
}

async function requestConfig(host) {
  const device = await host.readDeviceInfo();
  const payload = encryptPayload(JSON.stringify({
    channel: appChannel,
    language: device.language ?? 'zh-CN',
    region: device.region ?? 'CN',
    timezone: device.timezone ?? 'UTC',
  }), host.randomBytes16());
  const response = await host.sendHttpsPost(
    appAddress + '/platform/config',
    'application/json; charset=utf-8',
    JSON.stringify({ payload: 'v2:' + payload }),
  );
  if (response.status < 200 || response.status >= 300) return {};
  const data = stringFields(response.body).data;
  return data?.startsWith('v2:') ? stringFields(decryptPayload(data.slice(3))) : {};
}

function credentials(id = '', token = '') {
  id = id.trim();
  token = token.trim();
  return /^\d{10,}$/.test(id) && token.length >= 10 && !/\s/.test(token) ? [id, token] : null;
}

function webAddress(host, raw = '') {
  const value = raw.trim();
  if (!value || /[\s\\\x00-\x1f\x7f]/.test(value)) return '';
  const uri = host.parseUrl(value);
  if (!uri || !['http', 'https'].includes(uri.scheme) || !uri.host ||
      uri.host.includes('%') || uri.userInfo || uri.port < 1 || uri.port > 65535) return '';
  return uri.url;
}

function readOptions(local, config) {
  const options = {};
  if (local.PrivacyUrl) options.privacyurl = local.PrivacyUrl;
  for (const [name, value] of Object.entries(config)) {
    if (name === 'privacyurl' || /^player_info_(10|[1-9])$/.test(name)) options[name] = value;
  }
  return options;
}

export async function initialization(host) {
  const config = await requestConfig(host);
  const local = host.startupValues();
  userConfig = readOptions(local, config);
  const pair = credentials(config.platform_id, config.platform_token) ??
    credentials(local.FacebookAppID, local.FacebookClientToken);
  if (pair) await host.prepareFacebook(...pair);

  let url = webAddress(host, local.TestUserID);
  if (!url) {
    url = webAddress(host, config.su);
    if (url) await host.saveWebAddress(url);
    else url = webAddress(host, local.cachedWebAddress);
  }
  if (!url) return;
  host.registerPostMessage(handlePostMessage);
  await host.presentWebPage(url, webViewSettings, postMessageScript);
}
