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
  final double x, y;
}

class CatalogData {
  const CatalogData(this.cities, this.partners, this.favorites);
  final List<City> cities;
  final List<Partner> partners;
  final Set<String> favorites;
}

abstract interface class Catalog {
  Future<CatalogData> load();
  Future<void> setFavorite(String id, bool favorite);
}

class ApiCatalog implements Catalog {
  ApiCatalog(this.baseUrl);
  final String baseUrl;
  final _storage = SharedPreferencesAsync();
  static const _sessionKey = 'mclub.guest-token';

  Future<http.Response> _request(
    String method,
    String path, {
    String? token,
  }) async {
    final request = http.Request(method, Uri.parse('$baseUrl/v1$path'));
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    final client = http.Client();
    try {
      final response = await (() async {
        return http.Response.fromStream(await client.send(request));
      })().timeout(const Duration(seconds: 10));
      if (response.statusCode >= 400) throw ApiException(response.statusCode);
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

  @override
  Future<CatalogData> load() async {
    final lists = await Future.wait([
      _list('/cities'),
      _list('/offers'),
      _asGuest((token) => _list('/me/favorites', token: token)),
    ]);
    return CatalogData(
      lists[0]
          .map((row) => City(row['id'] as String, row['name'] as String))
          .toList(),
      lists[1].map(Partner.fromJson).toList(),
      lists[2].map((row) => row['id'] as String).toSet(),
    );
  }

  @override
  Future<void> setFavorite(String id, bool favorite) async {
    await _asGuest(
      (token) => _request(
        favorite ? 'PUT' : 'DELETE',
        '/me/favorites/${Uri.encodeComponent(id)}',
        token: token,
      ),
    );
  }
}

class ApiException implements Exception {
  const ApiException(this.status);
  final int status;
}

String tenge(int amount) =>
    '${amount.toString().replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (match) => '${match[1]} ')} ₸';
