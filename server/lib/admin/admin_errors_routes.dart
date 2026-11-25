import 'package:logging/logging.dart';
import 'package:shared/shared.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'admin_errors_pages.dart';
import 'admin_errors_store.dart';
import 'admin_http.dart';
import 'admin_log_store.dart';
import 'admin_pages.dart';
import 'admin_panel.dart';
import 'admin_sessions.dart';

final _log = Logger('admin');

class AdminErrorsRoutes {
  AdminErrorsRoutes(this.panel) : store = AdminErrorsStore(panel.db);

  final AdminPanel panel;
  final AdminErrorsStore store;

  void addRoutes(Router router) {
    router
      ..get(adminErrorsPath, panel.page(_list))
      ..get('$adminErrorsPath/<id>', panel.page(_card))
      ..get('$adminErrorsPath/<id>/delete', panel.page(_deleteConfirm))
      ..post('$adminErrorsPath/<id>/delete', panel.action(_delete));
  }

  AdminChrome _chrome(AdminSession session) =>
      AdminChrome(csrf: session.csrf, section: AdminSection.errors);

  Future<Response> _list(
    Request request,
    AdminSession session,
    String ip,
  ) async {
    final query = adminQuery(request);
    final filter = ErrorKindFilter.parse(query['kind']);
    final page = adminPageNumber(query['page']);
    final list = await store.list(filter, page: page);
    _log.fine(
      'admin errors list kind=${filter.code} page=$page/${list.pages} '
      'shown=${list.rows.length} total=${list.total}',
    );
    return adminHtml(
      200,
      renderErrorsList(
        list,
        filter,
        chrome: _chrome(session),
        notice: query['done'],
      ),
    );
  }

  Future<Response> _card(
    Request request,
    AdminSession session,
    String ip,
  ) async {
    final id = _id(request);
    final card = id == null ? null : await store.card(id);
    if (card == null) return _notFound(request, session);
    await panel.adminLog.write(
      AdminAction.errorView,
      at: panel.now(),
      ip: ip,
      objectId: card.id,
    );
    _log.fine(
      'admin error card id=${card.id} kind=${card.kind} '
      'stack=${card.stack == null ? 'none' : 'set'} '
      'logs=${card.logs == null ? 'none' : 'set'}',
    );
    return adminHtml(200, renderErrorCard(card, chrome: _chrome(session)));
  }

  Future<Response> _deleteConfirm(
    Request request,
    AdminSession session,
    String ip,
  ) async {
    final id = _id(request);
    final card = id == null ? null : await store.card(id);
    if (card == null) return _notFound(request, session);
    return adminHtml(
      200,
      renderErrorDeleteConfirm(card, chrome: _chrome(session)),
    );
  }

  Future<Response> _delete(
    Request request,
    AdminSession session,
    Map<String, String> form,
    String ip,
  ) async {
    final sw = Stopwatch()..start();
    final id = _id(request);
    final deleted = id != null && await store.delete(id);
    if (!deleted) return _notFound(request, session);
    await panel.adminLog.write(
      AdminAction.errorDelete,
      at: panel.now(),
      ip: ip,
      objectId: id,
    );
    _log.info(
      'admin action=delete_error id=$id in ${sw.elapsedMilliseconds}ms',
    );
    return adminRedirect('$adminErrorsPath?done=deleted');
  }

  String? _id(Request request) {
    final id = request.params['id'];
    return id != null && isUuid(id) ? id.toLowerCase() : null;
  }

  Response _notFound(Request request, AdminSession session) {
    _log.info(
      'admin client error not found ${request.method} '
      '${logSafeHeader(request.requestedUri.path)} → 404',
    );
    return adminHtml(
      404,
      renderAdminMessage(
        title: 'Отчёт не найден',
        text:
            'Такого отчёта нет: он удалён, убран по сроку или адрес неверный.',
        chrome: _chrome(session),
        backHref: adminErrorsPath,
        backLabel: 'К падениям',
      ),
    );
  }
}
