import 'dart:async';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;

export 'dart:io'
    show
        HttpException,
        IOException,
        SocketException,
        HandshakeException,
        HttpStatus;

/// Web image_picker returns a browser blob URL.
typedef File = XFile;

File pickedFile(XFile file) => file;

extension UploadName on File {
  // A blob URL contains no extension. Retain the picked image type and
  // keep arbitrary user filenames out of multipart headers.
  Uri get uri {
    final ext = name.toLowerCase().split('.').last;
    final suffix = const {'jpg', 'jpeg', 'png', 'webp'}.contains(ext)
        ? ext
        : 'jpg';
    return Uri(path: 'photo.$suffix');
  }
}

ImageProvider pickedImage(File file) => NetworkImage(file.path);

abstract final class Platform {
  static const isAndroid = false;
  static const isIOS = false;
}

abstract final class ContentType {
  static const json = 'application/json; charset=utf-8';
}

class HttpHeaders {
  static const authorizationHeader = 'authorization';
  static const contentTypeHeader = 'content-type';
  final _values = <String, String>{};
  void set(String name, String value) => _values[name] = value;
  set contentType(String value) => set(contentTypeHeader, value);
}

/// Small adapter for AIRway's existing JSON and multipart API calls. Keep
/// bearer tokens on this origin, including when an endpoint redirects.
class HttpClient {
  final _client = http.Client();
  Duration? connectionTimeout;

  Future<HttpClientRequest> openUrl(String method, Uri uri) async {
    if (uri.origin != Uri.base.origin ||
        uri.userInfo.isNotEmpty ||
        !(uri.path.startsWith('/api/v1/') || uri.path == '/healthz/')) {
      throw ArgumentError('Invalid AIRway endpoint.');
    }
    return HttpClientRequest(_client, http.Request(method, uri), connectionTimeout);
  }

  Future<HttpClientRequest> getUrl(Uri uri) => openUrl('GET', uri);
  Future<HttpClientRequest> postUrl(Uri uri) => openUrl('POST', uri);
  Future<HttpClientRequest> patchUrl(Uri uri) => openUrl('PATCH', uri);
  void close({bool force = false}) => _client.close();
}

class HttpClientRequest {
  HttpClientRequest(this._client, this._request, this._timeout);
  final http.Client _client;
  final http.Request _request;
  final Duration? _timeout;
  final headers = HttpHeaders();
  final _body = BytesBuilder();
  int? contentLength;
  set followRedirects(bool enabled) {
    if (enabled) {
      throw UnsupportedError('Redirects are disabled for AIRway requests.');
    }
  }

  void add(List<int> bytes) => _body.add(bytes);

  Future<HttpClientResponse> close() async {
    if (contentLength != null && contentLength != _body.length) {
      throw StateError('Incorrect request length.');
    }
    _request.followRedirects = false;
    _request.headers.addAll(headers._values);
    if (_body.isNotEmpty) _request.bodyBytes = _body.takeBytes();
    try {
      final response = await _client
          .send(_request)
          .timeout(_timeout ?? const Duration(seconds: 25));
      return HttpClientResponse(response);
    } on http.ClientException {
      throw const SocketException('AIRway connection failed.');
    }
  }
}

class HttpClientResponse extends StreamView<List<int>> {
  HttpClientResponse(http.StreamedResponse response)
    : statusCode = response.statusCode,
      super(response.stream);
  final int statusCode;
}
