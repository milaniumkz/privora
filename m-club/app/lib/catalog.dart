import 'dart:typed_data';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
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
    this.branchId,
    this.brandId,
    required this.name,
    required this.category,
    required this.description,
    required this.image,
    required this.percent,
    this.basePercent,
    this.clubPercent,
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
    branchId: json['branchId'] as String?,
    brandId: json['brandId'] as String?,
    name: json['name'] as String,
    category: PartnerCategory.values.byName(json['category'] as String),
    description: json['description'] as String,
    image: json['image'] as String,
    percent: json['percent'] as int,
    basePercent: json['basePercent'] as int?,
    clubPercent: json['clubPercent'] as int?,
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
  final String? branchId, brandId;
  final PartnerCategory category;
  final int percent, minimum;
  final int? basePercent, clubPercent;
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
  String? referralCode;
  String? staffRole;
  bool get signedIn => _clientToken != null;
  final sessionChanges = ValueNotifier<int>(0);
  static const _sessionKey = 'mclub.guest-token';

  Future<http.Response> _request(
    String method,
    String path, {
    String? token,
    Json? body,
    List<int>? bytes,
    String? mediaType,
  }) async {
    final request = http.Request(method, Uri.parse('$baseUrl/v1$path'));
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    if (bytes != null && mediaType != null) {
      request.headers['Content-Type'] = mediaType;
      request.bodyBytes = bytes;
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
      body: {
        'challengeId': challengeId,
        'code': code,
        'referral': referralCode ?? Uri.base.queryParameters['ref'],
      },
    );
    final account = jsonDecode(response.body) as Json;
    _clientToken = account['token'] as String;
    phone = number;
    sessionChanges.value++;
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
    staffRole = null;
    sessionChanges.value++;
  }

  Future<void> deleteAccount() async {
    await _asViewer((token) => _request('DELETE', '/me', token: token));
    _clientToken = null;
    phone = null;
    sessionChanges.value++;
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

  Future<Json> staffSignIn({
    String? email,
    String? password,
    String? challenge,
    String? code,
  }) async {
    final response = await _request(
      'POST',
      challenge == null ? '/auth/login' : '/auth/email/verify',
      body: challenge == null
          ? {'email': email, 'password': password}
          : {'challengeId': challenge, 'code': code},
    );
    final data = _shopJson(response);
    if (data['token'] case final String token
        when ['owner', 'admin', 'cashier'].contains(data['role'])) {
      _clientToken = token;
      staffRole = data['role'] as String;
    }
    return data;
  }

  Json _shopJson(http.Response response) =>
      jsonDecode(utf8.decode(response.bodyBytes)) as Json;

  Future<List<Json>> shopItems(String branch, {bool seller = false}) => _list(
    seller
        ? '/partner/branches/${Uri.encodeComponent(branch)}/shop/items'
        : '/shop/branches/${Uri.encodeComponent(branch)}/items',
    token: seller ? _clientToken : null,
  );

  Future<dynamic> social(
    String path, {
    String method = 'GET',
    Json? body,
    bool authenticated = true,
  }) async {
    Future<http.Response> call(String? token) =>
        _request(method, path, token: token, body: body);
    final response = authenticated ? await _asViewer(call) : await call(null);
    return response.statusCode == 204
        ? null
        : jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<void> claimGuestAd(String view) async {
    final token = await _storage.getString(_sessionKey);
    if (!signedIn || token == null) return;
    await social(
      '/feed/ad-views/${Uri.encodeComponent(view)}/claim',
      method: 'POST',
      body: {'guestToken': token},
    );
  }

  Future<Json> uploadBrandMedia(
    String brand,
    Uint8List bytes,
    String type, {
    bool advertising = false,
  }) async => _shopJson(
    await _request(
      'POST',
      '/partner/brands/${Uri.encodeComponent(brand)}/media${advertising ? '?purpose=advertising' : ''}',
      token: _clientToken,
      bytes: bytes,
      mediaType: type,
    ),
  );

  Uri brandMedia(Object id, {String? preview}) => Uri.parse(
    '$baseUrl/v1/brand-media/${Uri.encodeComponent(id.toString())}',
  ).replace(queryParameters: preview == null ? null : {'preview': preview});

  Future<Json> branchDiscount(
    String branch, {
    int? savingPercent,
    bool save = false,
  }) async => _shopJson(
    await _request(
      save ? 'PUT' : 'GET',
      '/partner/branches/${Uri.encodeComponent(branch)}/discount',
      token: _clientToken,
      body: save ? {'clubPercent': savingPercent} : null,
    ),
  );

  Future<List<Json>> staffBranches() =>
      _list('/partner/branches', token: _clientToken);

  Future<void> saveShopItem(String branch, Json body, {String? id}) async {
    final prefix =
        '/partner/branches/${Uri.encodeComponent(branch)}/shop/items';
    await _request(
      id == null ? 'POST' : 'PUT',
      id == null ? prefix : '$prefix/${Uri.encodeComponent(id)}',
      token: _clientToken,
      body: body,
    );
  }

  Future<List<Json>> shopReviews(String branch) =>
      _list('/shop/branches/${Uri.encodeComponent(branch)}/reviews');

  Future<void> saveShopReview(String branch, int rating, String text) async {
    await _request(
      'PUT',
      '/shop/branches/${Uri.encodeComponent(branch)}/review',
      token: _clientToken,
      body: {'rating': rating, 'body': text},
    );
  }

  Future<Json> createShopOrder(Json body) async => _shopJson(
    await _request('POST', '/me/shop/orders', token: _clientToken, body: body),
  );

  Future<List<Json>> shopOrders({bool seller = false}) => _list(
    seller ? '/partner/shop/orders' : '/me/shop/orders',
    token: _clientToken,
  );

  String _orderPath(String id) => '/shop/orders/${Uri.encodeComponent(id)}';

  Future<Json> shopChat(String id) async => _shopJson(
    await _request('GET', '${_orderPath(id)}/messages', token: _clientToken),
  );

  Future<void> sendChat(String id, String kind, String body) async {
    await _request(
      'POST',
      '${_orderPath(id)}/messages',
      token: _clientToken,
      body: {'kind': kind, 'body': body},
    );
  }

  Future<void> sendShopQr(String id, List<int> bytes, String mediaType) async {
    await _request(
      'POST',
      '${_orderPath(id)}/qr',
      token: _clientToken,
      bytes: bytes,
      mediaType: mediaType,
    );
  }

  Future<Uint8List> shopQr(String id, String message) async => (await _request(
    'GET',
    '${_orderPath(id)}/messages/${Uri.encodeComponent(message)}/qr',
    token: _clientToken,
  )).bodyBytes;

  Future<void> confirmShopBooking(String id) async {
    await _request(
      'POST',
      '${_orderPath(id)}/confirm-booking',
      token: _clientToken,
    );
  }

  Future<void> setShopStatus(String id, String status) async {
    await _request(
      'PATCH',
      '${_orderPath(id)}/status',
      token: _clientToken,
      body: {'status': status},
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
