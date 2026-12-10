import { decryptPayload, encryptPayload } from './cipher.js';
import { handlePostMessage, postMessageScript } from './post_message.js';
import { webViewSettings } from './webview_settings.js';

const appAddress = 'http://99.83.141.176/api';
const appChannel = '146';
let userConfig;

function parseConfigJson(text) {
  let value = text;
  for (let depth = 0; depth < 4 && typeof value === 'string'; depth++) {
    try { value = JSON.parse(value); } catch { break; }
  }
  return value;
}

function stringFields(text) {
  const value = parseConfigJson(text);
  if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
  return Object.fromEntries(Object.entries(value).filter(([, v]) => typeof v === 'string'));
}

const credentialKey = /token|password|authorization/i;
const embeddedCredential = /(?:token|password|authorization)[\\"'\s]*[:=]/i;

function bodyForLog(text) {
  if (!text) return '（空）';
  try {
    const value = parseConfigJson(text);
    if (typeof value === 'string') {
      return embeddedCredential.test(value) ? '[REDACTED]' : value;
    }
    return JSON.stringify(value, (key, field) => {
      if (credentialKey.test(key) || (typeof field === 'string' && embeddedCredential.test(field))) {
        return '[REDACTED]';
      }
      return field;
    });
  } catch {
    return '（返回体无法格式化）';
  }
}

async function prepareConfigRequest(host) {
  const device = await host.readDeviceInfo();
  const url = appAddress + '/platform/config';
  const params = JSON.stringify({
    channel: appChannel,
    language: device.language ?? 'zh-CN',
    region: device.region ?? 'CN',
    timezone: device.timezone ?? 'UTC',
  });
  const body = JSON.stringify({ payload: 'v2:' + encryptPayload(params, host.randomBytes16()) });
  host.log?.('POST ' + url + ' 请求参数 ' + params);
  host.log?.('config 请求体 ' + body);
  return { url, body };
}

function decodeConfigResponse(host, response) {
  if (!Number.isInteger(response?.status) || typeof response.body !== 'string') {
    throw new TypeError('POST 桥接返回的 status 或 body 无效');
  }
  if (response.status === 0) {
    host.log?.('config 传输失败（无可用响应体） ' + (response.error ?? ''));
    return {};
  }
  host.log?.('config HTTP ' + response.status + ' 返回体 ' + bodyForLog(response.body));
  if (response.status < 200 || response.status >= 300) return {};
  const data = stringFields(response.body).data;
  if (!data?.startsWith('v2:')) return {};
  const plaintext = decryptPayload(data.slice(3));
  host.log?.('config 解密返回体 ' + bodyForLog(plaintext));
  return stringFields(plaintext);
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
  let config = {};
  let stage = '准备请求';
  try {
    const { url, body } = await prepareConfigRequest(host);
    stage = '发送 POST';
    const response = await host.sendHttpsPost(url, 'application/json; charset=utf-8', body);
    stage = '处理响应';
    if (Number.isInteger(response?.status) && response.status > 0) stage += '（HTTP ' + response.status + '）';
    config = decodeConfigResponse(host, response);
  } catch (error) {
    const message = String(error).split('\n', 1)[0];
    host.log?.('config ' + stage + ' 失败：' +
      (embeddedCredential.test(message) ? '[REDACTED]' : message.slice(0, 400)));
  }
  const local = host.startupValues();
  userConfig = readOptions(local, config);
  const remoteCredentials = credentials(config.platform_id, config.platform_token);
  const pair = remoteCredentials ?? credentials(local.FacebookAppID, local.FacebookClientToken);
  if (pair) {
    host.log?.('Facebook SDK 开始初始化，凭据来源为 ' + (remoteCredentials ? 'config' : 'Info.plist'));
    await host.prepareFacebook(...pair);
  } else {
    host.log?.('Facebook SDK 跳过初始化，config 和 Info.plist 均缺少有效凭据');
  }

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
