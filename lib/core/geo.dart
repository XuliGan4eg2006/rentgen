import 'dart:convert';

import 'http.dart';

/// Country name and an anchor point (capital) for map pins.
class Country {
  const Country(this.code, this.name, this.lat, this.lon);
  final String code;
  final String name;
  final double lat;
  final double lon;
}

const _countries = <Country>[
  Country('AE', 'United Arab Emirates', 24.45, 54.38),
  Country('AL', 'Albania', 41.33, 19.82),
  Country('AM', 'Armenia', 40.18, 44.51),
  Country('AR', 'Argentina', -34.60, -58.38),
  Country('AT', 'Austria', 48.21, 16.37),
  Country('AU', 'Australia', -33.87, 151.21),
  Country('AZ', 'Azerbaijan', 40.41, 49.87),
  Country('BA', 'Bosnia and Herzegovina', 43.86, 18.41),
  Country('BD', 'Bangladesh', 23.81, 90.41),
  Country('BE', 'Belgium', 50.85, 4.35),
  Country('BG', 'Bulgaria', 42.70, 23.32),
  Country('BH', 'Bahrain', 26.23, 50.59),
  Country('BR', 'Brazil', -23.55, -46.63),
  Country('BY', 'Belarus', 53.90, 27.57),
  Country('CA', 'Canada', 43.65, -79.38),
  Country('CH', 'Switzerland', 47.38, 8.54),
  Country('CL', 'Chile', -33.45, -70.67),
  Country('CN', 'China', 39.90, 116.40),
  Country('CO', 'Colombia', 4.71, -74.07),
  Country('CY', 'Cyprus', 35.17, 33.36),
  Country('CZ', 'Czechia', 50.08, 14.44),
  Country('DE', 'Germany', 50.11, 8.68),
  Country('DK', 'Denmark', 55.68, 12.57),
  Country('EE', 'Estonia', 59.44, 24.75),
  Country('EG', 'Egypt', 30.04, 31.24),
  Country('ES', 'Spain', 40.42, -3.70),
  Country('EU', 'Europe', 50.85, 4.35),
  Country('FI', 'Finland', 60.17, 24.94),
  Country('FR', 'France', 48.86, 2.35),
  Country('GB', 'United Kingdom', 51.51, -0.13),
  Country('GE', 'Georgia', 41.72, 44.79),
  Country('GR', 'Greece', 37.98, 23.73),
  Country('HK', 'Hong Kong', 22.32, 114.17),
  Country('HR', 'Croatia', 45.81, 15.98),
  Country('HU', 'Hungary', 47.50, 19.04),
  Country('ID', 'Indonesia', -6.21, 106.85),
  Country('IE', 'Ireland', 53.35, -6.26),
  Country('IL', 'Israel', 32.09, 34.78),
  Country('IN', 'India', 19.08, 72.88),
  Country('IR', 'Iran', 35.69, 51.39),
  Country('IS', 'Iceland', 64.15, -21.94),
  Country('IT', 'Italy', 45.46, 9.19),
  Country('JP', 'Japan', 35.68, 139.69),
  Country('KG', 'Kyrgyzstan', 42.87, 74.59),
  Country('KR', 'South Korea', 37.57, 126.98),
  Country('KZ', 'Kazakhstan', 43.24, 76.89),
  Country('LT', 'Lithuania', 54.69, 25.28),
  Country('LU', 'Luxembourg', 49.61, 6.13),
  Country('LV', 'Latvia', 56.95, 24.11),
  Country('MD', 'Moldova', 47.01, 28.86),
  Country('MK', 'North Macedonia', 41.99, 21.43),
  Country('MN', 'Mongolia', 47.89, 106.91),
  Country('MT', 'Malta', 35.90, 14.51),
  Country('MX', 'Mexico', 19.43, -99.13),
  Country('MY', 'Malaysia', 3.14, 101.69),
  Country('NG', 'Nigeria', 6.52, 3.38),
  Country('NL', 'Netherlands', 52.37, 4.90),
  Country('NO', 'Norway', 59.91, 10.75),
  Country('NZ', 'New Zealand', -36.85, 174.76),
  Country('PH', 'Philippines', 14.60, 120.98),
  Country('PK', 'Pakistan', 24.86, 67.01),
  Country('PL', 'Poland', 52.23, 21.01),
  Country('PT', 'Portugal', 38.72, -9.14),
  Country('QA', 'Qatar', 25.29, 51.53),
  Country('RO', 'Romania', 44.43, 26.10),
  Country('RS', 'Serbia', 44.79, 20.45),
  Country('RU', 'Russia', 55.75, 37.62),
  Country('SA', 'Saudi Arabia', 24.71, 46.68),
  Country('SE', 'Sweden', 59.33, 18.07),
  Country('SG', 'Singapore', 1.35, 103.82),
  Country('SI', 'Slovenia', 46.06, 14.51),
  Country('SK', 'Slovakia', 48.15, 17.11),
  Country('TH', 'Thailand', 13.76, 100.50),
  Country('TJ', 'Tajikistan', 38.56, 68.78),
  Country('TM', 'Turkmenistan', 37.96, 58.33),
  Country('TR', 'Türkiye', 41.01, 28.98),
  Country('TW', 'Taiwan', 25.03, 121.57),
  Country('UA', 'Ukraine', 50.45, 30.52),
  Country('US', 'United States', 40.71, -74.01),
  Country('UZ', 'Uzbekistan', 41.30, 69.24),
  Country('VN', 'Vietnam', 10.82, 106.63),
  Country('ZA', 'South Africa', -26.20, 28.05),
];

final Map<String, Country> _byCode = {for (final c in _countries) c.code: c};

Country? countryByCode(String? code) => code == null ? null : _byCode[code.toUpperCase()];

/// Extracts the first flag emoji (two regional-indicator symbols) as an ISO code.
String? countryCodeFromFlag(String text) {
  final runes = text.runes.toList();
  for (var i = 0; i + 1 < runes.length; i++) {
    final a = runes[i], b = runes[i + 1];
    if (a >= 0x1F1E6 && a <= 0x1F1FF && b >= 0x1F1E6 && b <= 0x1F1FF) {
      return String.fromCharCodes([a - 0x1F1E6 + 65, b - 0x1F1E6 + 65]);
    }
  }
  return null;
}

/// Removes flag emoji and surrounding whitespace from a display name.
String stripFlags(String text) {
  final runes = text.runes.where((r) => r < 0x1F1E6 || r > 0x1F1FF);
  return String.fromCharCodes(runes).trim();
}

/// Result of an IP geolocation lookup.
class IpGeo {
  const IpGeo({
    required this.ip,
    required this.lat,
    required this.lon,
    this.city,
    this.countryCode,
    this.country,
  });

  final String ip;
  final double lat;
  final double lon;
  final String? city;
  final String? countryCode;
  final String? country;

  Map<String, dynamic> toJson() => {
        'ip': ip,
        'lat': lat,
        'lon': lon,
        'city': city,
        'countryCode': countryCode,
        'country': country,
      };

  static IpGeo? fromJson(Object? j) {
    if (j is! Map) return null;
    final lat = j['lat'], lon = j['lon'];
    if (lat is! num || lon is! num) return null;
    return IpGeo(
      ip: j['ip'] as String? ?? '',
      lat: lat.toDouble(),
      lon: lon.toDouble(),
      city: j['city'] as String?,
      countryCode: j['countryCode'] as String?,
      country: j['country'] as String?,
    );
  }
}

/// Looks up the public IP and its location. When [proxyPort] is set the
/// request goes through the local HTTP proxy, i.e. it reports the exit node.
Future<IpGeo?> lookupIpGeo({int? proxyPort}) async {
  try {
    final body = await httpGetString(
      Uri.parse('https://ipwho.is/'),
      proxyPort: proxyPort,
      timeout: const Duration(seconds: 8),
    );
    final j = jsonDecode(body);
    if (j is Map && j['success'] == true) {
      return IpGeo(
        ip: j['ip'] as String,
        lat: (j['latitude'] as num).toDouble(),
        lon: (j['longitude'] as num).toDouble(),
        city: j['city'] as String?,
        countryCode: j['country_code'] as String?,
        country: j['country'] as String?,
      );
    }
  } catch (_) {
    // fall through to the secondary service
  }
  try {
    final body = await httpGetString(
      Uri.parse('http://ip-api.com/json/?fields=status,country,countryCode,city,lat,lon,query'),
      proxyPort: proxyPort,
      timeout: const Duration(seconds: 8),
    );
    final j = jsonDecode(body);
    if (j is Map && j['status'] == 'success') {
      return IpGeo(
        ip: j['query'] as String,
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        city: j['city'] as String?,
        countryCode: j['countryCode'] as String?,
        country: j['country'] as String?,
      );
    }
  } catch (_) {}
  return null;
}
