import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

typedef Json = Map<String, dynamic>;

enum PartnerCategory {
  all('Все'),
  coffee('Кофе и еда'),
  beauty('Красота'),
  auto('Авто');

  const PartnerCategory(this.label);
  final String label;
}

class City {
  const City(this.id, this.name);
  final String id;
  final String name;
}

class Partner {
  const Partner({
    required this.id,
    required this.cityId,
    required this.name,
    required this.category,
    required this.description,
    required this.image,
    required this.percent,
    required this.address,
    required this.hours,
    required this.phone,
    required this.terms,
    required this.restrictions,
    required this.minimum,
    this.maximumDiscount,
    this.startsAt,
    this.endsAt,
    this.latitude,
    this.longitude,
    required this.x,
    required this.y,
  });

  factory Partner.fromJson(Json json) => Partner(
    id: json['id'] as String,
    cityId: json['cityId'] as String,
    name: json['name'] as String,
    category: PartnerCategory.values.byName(json['category'] as String),
    description: json['description'] as String,
    image: json['image'] as String,
    percent: json['percent'] as int,
    address: json['address'] as String,
    hours: json['hours'] as String,
    phone: json['phone'] as String,
    terms: json['terms'] as String,
    restrictions: json['restrictions'] as String,
    minimum: json['minimum'] as int,
    maximumDiscount: json['maximumDiscount'] as int?,
    startsAt: DateTime.tryParse(json['startsAt'] as String? ?? ''),
    endsAt: DateTime.tryParse(json['endsAt'] as String? ?? ''),
    latitude: (json['latitude'] as num?)?.toDouble(),
    longitude: (json['longitude'] as num?)?.toDouble(),
    x: (json['x'] as num).toDouble(),
    y: (json['y'] as num).toDouble(),
  );

  final String id,
      cityId,
      name,
      description,
      image,
      address,
      hours,
      phone,
      terms,
      restrictions;
  final PartnerCategory category;
  final int percent, minimum;
  final int? maximumDiscount;
  final DateTime? startsAt, endsAt;
  final double x, y;
  final double? latitude, longitude;
}

class CatalogData {
  const CatalogData(
    this.cities,
    this.partners,
    this.favorites, [
    this.config = const {},
  ]);
  final List<City> cities;
  final List<Partner> partners;
  final Set<String> favorites;
  final Json config;
}

class MembershipSummary {
  const MembershipSummary(this.active, this.expires, this.savings);

  final bool active;
  final DateTime? expires;
  final int savings;
}

abstract interface class Catalog {
  Future<CatalogData> load();
  Future<void> setFavorite(String id, bool favorite);
}

class ApiCatalog implements Catalog {
  ApiCatalog(this.baseUrl);
  final String baseUrl;
  final _storage = SharedPreferencesAsync();
  String? _clientToken;
  String? phone;
  bool get signedIn => _clientToken != null;
  static const _sessionKey = 'mclub.guest-token';

  Future<http.Response> _request(
    String method,
    String path, {
    String? token,
    Json? body,
  }) async {
    final request = http.Request(method, Uri.parse('$baseUrl/v1$path'));
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final client = http.Client();
    try {
      final response = await (() async {
        return http.Response.fromStream(await client.send(request));
      })().timeout(const Duration(seconds: 10));
      if (response.statusCode >= 400) {
        String? code;
        try {
          code = (jsonDecode(response.body) as Json)['error'] as String?;
        } on FormatException {
          // A proxy can return a plain-text error.
        } on TypeError {
          // A proxy can return a non-API JSON response.
        }
        throw ApiException(response.statusCode, code);
      }
      return response;
    } finally {
      client.close();
    }
  }

  Future<List<Json>> _list(String path, {String? token}) async {
    final response = await _request('GET', path, token: token);
    return (jsonDecode(utf8.decode(response.bodyBytes)) as List).cast<Json>();
  }

  Future<String> _guestToken() async {
    final existing = await _storage.getString(_sessionKey);
    if (existing != null) return existing;
    final response = await _request('POST', '/auth/guest');
    final token = (jsonDecode(response.body) as Json)['token'] as String;
    await _storage.setString(_sessionKey, token);
    return token;
  }

  Future<T> _asGuest<T>(Future<T> Function(String) action) async {
    try {
      return await action(await _guestToken());
    } on ApiException catch (error) {
      if (error.status != 401) rethrow;
      await _storage.remove(_sessionKey);
      return action(await _guestToken());
    }
  }

  Future<T> _asViewer<T>(Future<T> Function(String) action) {
    final token = _clientToken;
    return token == null ? _asGuest(action) : action(token);
  }

  Future<bool> whatsAppAvailable() async {
    final response = await _request('GET', '/auth/whatsapp/status');
    return (jsonDecode(response.body) as Json)['available'] == true;
  }

  Future<String> requestWhatsAppCode(String number) async {
    final response = await _request(
      'POST',
      '/auth/whatsapp/start',
      body: {'phone': number},
    );
    return (jsonDecode(response.body) as Json)['challengeId'] as String;
  }

  Future<void> verifyWhatsAppCode(
    String challengeId,
    String code,
    String number,
  ) async {
    final response = await _request(
      'POST',
      '/auth/whatsapp/verify',
      body: {'challengeId': challengeId, 'code': code},
    );
    final account = jsonDecode(response.body) as Json;
    _clientToken = account['token'] as String;
    phone = number;
  }

  Future<void> signOut() async {
    final token = _clientToken;
    if (token != null) {
      try {
        await _request('POST', '/auth/logout', token: token);
      } on ApiException catch (error) {
        if (error.status != 401) rethrow;
      }
    }
    _clientToken = null;
    phone = null;
  }

  Future<void> deleteAccount() async {
    await _asViewer((token) => _request('DELETE', '/me', token: token));
    _clientToken = null;
    phone = null;
  }

  Future<List<Json>> ads(String city) =>
      _list('/ads?city=${Uri.encodeQueryComponent(city)}');

  String bannerUrl(String id, String city) =>
      '$baseUrl/v1/ads/${Uri.encodeComponent(id)}/image?city=${Uri.encodeQueryComponent(city)}';

  Future<void> adEvent(String id, String city, String kind) async {
    await _asViewer(
      (token) => _request(
        'POST',
        '/ads/${Uri.encodeComponent(id)}/events',
        token: token,
        body: {'city': city, 'kind': kind},
      ),
    );
  }

  Future<Json> subscriptionPlans() async {
    final response = await _request('GET', '/subscription/plans');
    return jsonDecode(response.body) as Json;
  }

  Future<Json?> subscriptionPayment({int? months}) => _asViewer((token) async {
    final result = await _request(
      months == null ? 'GET' : 'POST',
      '/me/subscription/payment',
      token: token,
      body: months == null ? null : {'months': months},
    );
    return jsonDecode(result.body) as Json?;
  });

  Future<Json> entitlement() => _asViewer((token) async {
    final response = await _request('GET', '/me/entitlement', token: token);
    return jsonDecode(response.body) as Json;
  });

  Future<List<Json>> history() =>
      _asViewer((token) => _list('/me/redemptions', token: token));

  Future<MembershipSummary> membershipSummary() async {
    final (entitlementData, redemptions) = await (
      entitlement(),
      history(),
    ).wait;
    final now = DateTime.now();
    var savings = 0;
    for (final redemption in redemptions) {
      final date = DateTime.tryParse(
        redemption['confirmed_at'] as String? ?? '',
      )?.toLocal();
      if (redemption['status'] == 'confirmed' &&
          date?.year == now.year &&
          date?.month == now.month) {
        savings += (redemption['discount'] as num?)?.toInt() ?? 0;
      }
    }
    return MembershipSummary(
      entitlementData['active'] == true,
      DateTime.tryParse(entitlementData['expiresAt'] as String? ?? ''),
      savings,
    );
  }

  Future<void> sendSupport(String message) async {
    await _asViewer(
      (token) => _request(
        'POST',
        '/support',
        token: token,
        body: {'message': message},
      ),
    );
  }

  Future<Json> capabilities() => _readCapabilities();

  Future<Json> _readCapabilities() async {
    final response = await _request('GET', '/capabilities');
    return jsonDecode(response.body) as Json;
  }

  Future<Json> receipt(
    String code, {
    required bool reserve,
    required bool commercial,
  }) => _asViewer((token) async {
    final operation = reserve ? 'reserve' : 'preview';
    final response = await _request(
      'POST',
      '/redemptions/${commercial ? '' : 'demo/'}$operation',
      token: token,
      body: {'code': code},
    );
    return jsonDecode(response.body) as Json;
  });

  @override
  Future<CatalogData> load() async {
    final config = _request('GET', '/app-config')
        .then((response) => jsonDecode(utf8.decode(response.bodyBytes)) as Json)
        .catchError((Object _) => <String, dynamic>{});
    final lists = await Future.wait([
      _list('/cities'),
      _list('/offers'),
      _asViewer(
        (token) => _list('/me/favorites', token: token),
      ).catchError((Object _) => <Json>[]),
    ]);
    return CatalogData(
      lists[0]
          .map((row) => City(row['id'] as String, row['name'] as String))
          .toList(),
      lists[1].map(Partner.fromJson).toList(),
      lists[2].map((row) => row['id'] as String).toSet(),
      await config,
    );
  }

  @override
  Future<void> setFavorite(String id, bool favorite) async {
    await _asViewer(
      (token) => _request(
        favorite ? 'PUT' : 'DELETE',
        '/me/favorites/${Uri.encodeComponent(id)}',
        token: token,
      ),
    );
  }
}

class ApiException implements Exception {
  const ApiException(this.status, [this.code]);
  final int status;
  final String? code;
}

String tenge(int amount) =>
    '${amount.toString().replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (match) => '${match[1]} ')} ₸';
