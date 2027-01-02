import 'dart:convert';
import 'package:airway/core/network/platform_io.dart';
import 'package:airway/core/network/response_body.dart';

import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';
import 'package:airway/features/catalog/data/vehicle_models.dart';

class CatalogApi {
  CatalogApi._();

  static Future<dynamic> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? data,
  }) async {
    final session = await SecureSessionStorage.readSession();

    if (session == null) {
      throw Exception('Please sign in again.');
    }

    Future<({int status, dynamic body})> call(String token) async {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);

      try {
        final request = await client.openUrl(
          method,
          Uri.parse('${AuthApi.baseUrl}$path'),
        );

        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $token',
        );

        if (data != null) {
          final bytes = utf8.encode(jsonEncode(data));
          request.headers.contentType = ContentType.json;
          request.contentLength = bytes.length;
          request.add(bytes);
        }

        final response = await request.close().timeout(
          const Duration(seconds: 15),
        );
        final text = await readAirwayBody(response);

        dynamic result;
        if (text.isNotEmpty) {
          result = jsonDecode(text);
        }

        return (status: response.statusCode, body: result);
      } finally {
        client.close(force: true);
      }
    }

    var result = await call(session.accessToken);

    if (result.status == 401) {
      final refreshed = await AuthApi.refreshSession(
        refreshToken: session.refreshToken,
      );

      if (refreshed == null) {
        await SecureSessionStorage.clearSession();
        throw Exception('Session expired. Please sign in again.');
      }

      final access = refreshed['access'] as String;

      await SecureSessionStorage.saveSession(
        accessToken: access,
        refreshToken:
            refreshed['refresh'] as String? ?? session.refreshToken,
      );
      result = await call(access);
    }

    if (result.status < 200 || result.status >= 300) {
      throw Exception(
        'AIRway request failed (${result.status}): ${result.body}',
      );
    }

    return result.body;
  }

  static Future<List<T>> _parseList<T>(
    dynamic result,
    T Function(Map<String, dynamic>) parse,
  ) async {
    final items = <T>[];
    dynamic page = result;
    final baseUri = Uri.parse(AuthApi.baseUrl);
    while (true) {
      if (page is List) {
        items.addAll(page.whereType<Map>().map(
          (e) => parse(Map<String, dynamic>.from(e)),
        ));
        break;
      }
      if (page is! Map || page['results'] is! List) {
        throw const FormatException('Unexpected catalog list response');
      }
      items.addAll((page['results'] as List).whereType<Map>().map(
        (e) => parse(Map<String, dynamic>.from(e)),
      ));
      final next = page['next'];
      if (next == null || next.toString().isEmpty) break;
      final nextUri = Uri.parse(next.toString());
      if (nextUri.hasAuthority &&
          (nextUri.scheme != baseUri.scheme ||
              nextUri.host != baseUri.host ||
              nextUri.port != baseUri.port)) {
        throw const FormatException('Catalog pagination URL changed API host');
      }
      final nextPath = '${nextUri.path}${nextUri.hasQuery ? '?${nextUri.query}' : ''}';
      page = await request(nextPath);
    }
    return items;
  }

  static Future<List<CatalogBanner>> listBanners({
    int? addressId,
  }) async {
    final query = <String, String>{};
    if (addressId != null) query['address_id'] = addressId.toString();
    final uri = Uri(
      path: '/api/v1/catalog/banners/',
      queryParameters: query.isEmpty ? null : query,
    );
    final result = await request(uri.toString());
    return _parseList(result, CatalogBanner.fromMap);
  }

  static Future<List<Category>> listCategories({
    int? addressId,
    String? audience,
    Map<String, dynamic>? categoryAnswers,
  }) async {
    final query = <String, String>{
      'launch_only': 'true',
      'priced_only': 'true',
    };
    if (addressId != null) query['address_id'] = addressId.toString();
    if (audience != null) query['audience'] = audience;
    if (categoryAnswers != null && categoryAnswers.isNotEmpty) {
      query['category_answers'] = jsonEncode(categoryAnswers);
    }
    final uri = Uri(
      path: '/api/v1/catalog/categories/',
      queryParameters: query.isEmpty ? null : query,
    );
    final result = await request(uri.toString());
    return _parseList(result, Category.fromMap);
  }

  static Future<List<Service>> listServices({
    int? category,
    bool? popular,
    int? addressId,
    String? audience,
    Map<String, dynamic>? categoryAnswers,
  }) async {
    final query = <String, String>{
      'launch_only': 'true',
      'priced_only': 'true',
    };
    if (category != null) query['category'] = category.toString();
    if (popular == true) query['is_popular'] = 'true';
    if (addressId != null) query['address_id'] = addressId.toString();
    if (audience != null) query['audience'] = audience;
    if (categoryAnswers != null && categoryAnswers.isNotEmpty) {
      query['category_answers'] = jsonEncode(categoryAnswers);
    }
    final uri = Uri(
      path: '/api/v1/catalog/services/',
      queryParameters: query.isEmpty ? null : query,
    );
    final result = await request(uri.toString());
    return _parseList(result, Service.fromMap);
  }

  static Future<Service> getService(
    int id, {
    int? addressId,
    String? audience,
    Map<String, dynamic>? categoryAnswers,
  }) async {
    final query = <String, String>{
      'launch_only': 'true',
      'priced_only': 'true',
      if (addressId != null) 'address_id': addressId.toString(),
      if (audience != null) 'audience': audience,
      if (categoryAnswers != null && categoryAnswers.isNotEmpty)
        'category_answers': jsonEncode(categoryAnswers),
    };
    final uri = Uri(
      path: '/api/v1/catalog/services/$id/',
      queryParameters: query,
    );
    final result = await request(uri.toString());
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Unexpected service detail response');
    }
    return Service.fromMap(Map<String, dynamic>.from(result));
  }


  static Future<List<VehicleMake>> listVehicleMakes(
    String vehicleType, {String? vehicleClass, String? search}
  ) async {
    final uri = Uri(
      path: '/api/v1/catalog/vehicle-makes/',
      queryParameters: {
        'vehicle_type': vehicleType,
        if (vehicleClass != null && vehicleClass.isNotEmpty) 'vehicle_class': vehicleClass,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
    );
    return _parseList(await request(uri.toString()), VehicleMake.fromMap);
  }

  static Future<List<VehicleModel>> listVehicleModels({
    required int makeId,
    required String vehicleType,
    String? vehicleClass,
    String? search,
  }) async {
    final uri = Uri(
      path: '/api/v1/catalog/vehicle-models/',
      queryParameters: {
        'make': makeId.toString(),
        'vehicle_type': vehicleType,
        if (vehicleClass != null && vehicleClass.isNotEmpty) 'vehicle_class': vehicleClass,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
    );
    return _parseList(await request(uri.toString()), VehicleModel.fromMap);
  }

  static Future<List<CustomerVehicle>> listSavedVehicles() async {
    return _parseList(await request('/api/v1/auth/vehicles/'), CustomerVehicle.fromMap);
  }

  static Future<CustomerVehicle> saveVehicle({
    required String vehicleType,
    int? vehicleModelId,
    String customMake = '',
    String customModel = '',
    String vehicleClass = '',
    String nickname = '',
    bool isDefault = false,
  }) async {
    final result = await request('/api/v1/auth/vehicles/', method: 'POST', data: {
      'vehicle_type': vehicleType,
      'vehicle_model': vehicleModelId,
      'custom_make': customMake,
      'custom_model': customModel,
      'vehicle_class': vehicleClass,
      'nickname': nickname,
      'is_default': isDefault,
    });
    return CustomerVehicle.fromMap(Map<String, dynamic>.from(result as Map));
  }

  static Future<CustomerVehicle> setDefaultVehicle(int vehicleId) async {
    final result = await request(
      '/api/v1/auth/vehicles/$vehicleId/set-default/',
      method: 'POST',
    );
    return CustomerVehicle.fromMap(Map<String, dynamic>.from(result as Map));
  }

  static Future<void> deleteSavedVehicle(int vehicleId) async {
    await request('/api/v1/auth/vehicles/$vehicleId/', method: 'DELETE');
  }
}