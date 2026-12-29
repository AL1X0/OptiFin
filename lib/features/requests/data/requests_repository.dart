import 'package:dio/dio.dart';

import '../../../core/network/api_failure.dart';
import '../domain/request_blocks.dart';

/// Greffon AskFin du serveur Jellyfin connecté (chemins relatifs : le jeton de la session suffit).
class RequestsRepository {
  RequestsRepository(this._dio);

  final Dio _dio;

  static const _root = 'AskFin/App';

  /// La recherche de sources et l'ouverture de session chez Ask peuvent être longues.
  static final _patient = Options(receiveTimeout: const Duration(seconds: 90));

  String get _base {
    final base = _dio.options.baseUrl;
    return '${base.endsWith('/') ? base : '$base/'}$_root';
  }

  /// L'onglet, ou null si le serveur n'a pas le greffon (ou l'a coupé). Lève une [ApiFailure] si le
  /// serveur ne répond pas : « pas de greffon » ne doit pas vouloir dire « pas de réseau ».
  Future<RequestsTab?> describe() async {
    try {
      final r = await _dio.get<dynamic>(_base);
      return RequestsTab.parse(r.data);
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status != null && status >= 400 && status < 500 && status != 401 && status != 408 && status != 429) return null;
      throw ApiFailure.from(e);
    }
  }

  Future<RequestsPageData> page(String page) =>
      _guard(() async => RequestsPageData.parse((await _dio.get<dynamic>('$_base/Page/$page', options: _patient)).data));

  Future<List<RequestOption>> options(String source, Map<String, Object> values) => _guard(() async {
    final r = await _dio.post<dynamic>('$_base/Options/$source', data: values, options: _patient);
    final data = r.data;
    return RequestOption.parseAll(data is Map ? data['options'] : null);
  });

  Future<RequestOutcome> act(String name, [Map<String, Object> values = const {}]) => _guard(
    () async =>
        RequestOutcome.parse((await _dio.post<dynamic>('$_base/Do/$name', data: values, options: _patient)).data),
  );

  Future<RequestNews> news() =>
      _guard(() async => RequestNews.parse((await _dio.get<dynamic>('$_base/News')).data));

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      throw ApiFailure.from(e);
    }
  }
}
