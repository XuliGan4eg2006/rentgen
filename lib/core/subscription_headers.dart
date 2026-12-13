/// Request headers of the Happ app. Some providers answer only them.
const kHappRequestHeaders = <String, String>{
  'user-agent': 'Happ/3.13.0',
  'x-device-os': 'Android',
  'x-device-locale': 'ru',
  'x-device-model': 'ELP-NX1',
  'x-ver-os': '15',
  'accept-encoding': 'gzip',
  'connection': 'close',
};

/// [kHappRequestHeaders] with `X-Hwid` set to [deviceId].
Map<String, String> happRequestHeaders(String deviceId) => {
  ...kHappRequestHeaders,
  'x-hwid': deviceId,
};
