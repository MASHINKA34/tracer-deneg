import 'package:logging/logging.dart';
import 'package:shared/shared.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../auth/temporary_password.dart';
import '../ws/ws_protocol.dart';
import 'admin_http.dart';
import 'admin_log_store.dart';
import 'admin_pages.dart';
import 'admin_panel.dart';
import 'admin_sessions.dart';
import 'admin_users_pages.dart';
import 'admin_users_store.dart';

final _log = Logger('admin');

class AdminUsersRoutes {
  AdminUsersRoutes(this.panel, this.passwords)
    : store = AdminUsersStore(panel.db);

  final AdminPanel panel;
  final TemporaryPasswords passwords;
  final AdminUsersStore store;

  void addRoutes(Router router) {
    router
      ..get(adminUsersPath, panel.page(_list))
      ..get('$adminUsersPath/<id>', panel.page(_card))
      ..get('$adminUsersPath/<id>/temp-password', panel.page(_confirm))
      ..post('$adminUsersPath/<id>/temp-password', panel.action(_issue));
  }

  AdminChrome _chrome(AdminSession session) =>
      AdminChrome(csrf: session.csrf, section: AdminSection.users);

  Future<Response> _list(
    Request request,
    AdminSession session,
    String ip,
  ) async {
    final query = adminQuery(request);
    final search = UserSearch(
      text: normalizeUserSearch(query['q']),
      withDeleted: query['deleted'] == '1',
    );
    final page = adminPageNumber(query['page']);
    final list = await store.list(search, page: page);
    _log.fine(
      'admin users list searchChars=${search.text?.runes.length ?? 0} '
      'withDeleted=${search.withDeleted} page=$page/${list.pages} '
      'shown=${list.rows.length} total=${list.total}',
    );
    return adminHtml(
      200,
      renderUsersList(list, search, chrome: _chrome(session)),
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
      AdminAction.userView,
      at: panel.now(),
      ip: ip,
      objectId: card.id,
    );
    _log.fine(
      'admin user card id=${card.id} deleted=${card.deleted} '
      'sessions=${card.sessions.length} budgets=${card.budgets} '
      'expenses=${card.expenses} recentExpenses=${card.recentExpenses} '
      'reports=${card.errorReports} feedback=${card.feedback} '
      'mustChangePassword=${card.mustChangePassword} '
      'tempExpired=${card.tempPasswordExpired}',
    );
    return adminHtml(
      200,
      renderUserCard(
        card,
        chrome: _chrome(session),
        notice: adminQuery(request)['done'],
      ),
    );
  }

  Future<Response> _confirm(
    Request request,
    AdminSession session,
    String ip,
  ) async {
    final id = _id(request);
    final card = id == null ? null : await store.card(id);
    final stamp = card == null || card.deleted
        ? null
        : await passwords.stampOf(card.id);
    if (card == null || stamp == null) {
      return _notFound(request, session, deleted: card?.deleted ?? false);
    }
    _log.fine(
      'admin temp password confirm shown id=${card.id} '
      'sessions=${card.sessions.length}',
    );
    return adminHtml(
      200,
      renderTempPasswordConfirm(card, stamp: stamp, chrome: _chrome(session)),
    );
  }

  Future<Response> _issue(
    Request request,
    AdminSession session,
    Map<String, String> form,
    String ip,
  ) async {
    final sw = Stopwatch()..start();
    final id = _id(request);
    if (id == null) return _notFound(request, session);
    final outcome = await passwords.issue(
      userId: id,
      stamp: form[adminStampField],
      audit: (tx) => panel.adminLog.write(
        AdminAction.tempPasswordIssue,
        at: panel.now(),
        ip: ip,
        objectId: id,
        tx: tx,
      ),
    );
    switch (outcome) {
      case TemporaryPasswordUserMissing():
        await panel.adminLog.write(
          AdminAction.tempPasswordIssue,
          at: panel.now(),
          ip: ip,
          objectId: id,
          outcome: adminOutcomeNotFound,
        );
        return _notFound(request, session);
      case TemporaryPasswordStale():
        await panel.adminLog.write(
          AdminAction.tempPasswordIssue,
          at: panel.now(),
          ip: ip,
          objectId: id,
          outcome: adminOutcomeStale,
        );
        final card = await store.card(id);
        if (card == null) return _notFound(request, session);
        _log.warning(
          'admin temp password not shown again user=$id → 409, the password '
          'was already issued from this form (resubmit or second tab)',
        );
        return adminHtml(
          409,
          renderTempPasswordStale(card, chrome: _chrome(session)),
        );
      case TemporaryPasswordIssued(:final sessionsRevoked, :final expiresAt):
        final sockets =
            panel.ws?.closeSessions(id, WsClose.sessionRevoked) ?? 0;
        _log.info(
          'admin temp password issued user=$id '
          'sessionsRevoked=$sessionsRevoked sockets=$sockets '
          'expiresIn=${temporaryPasswordTtl.inHours}h '
          'expiresAt=${encodeInstant(expiresAt)} ip=$ip '
          'in ${sw.elapsedMilliseconds}ms',
        );
        final card = await store.card(id);
        if (card == null) return _notFound(request, session);
        return adminHtml(
          200,
          renderTempPasswordShown(
            card,
            issued: outcome,
            sockets: sockets,
            chrome: _chrome(session),
          ),
        );
    }
  }

  String? _id(Request request) {
    final id = request.params['id'];
    return id != null && isUuid(id) ? id.toLowerCase() : null;
  }

  Response _notFound(
    Request request,
    AdminSession session, {
    bool deleted = false,
  }) {
    _log.info(
      'admin user not found ${request.method} '
      '${logSafeHeader(request.requestedUri.path)}'
      '${deleted ? ' (account deleted)' : ''} → 404',
    );
    return adminHtml(
      404,
      renderAdminMessage(
        title: 'Пользователь не найден',
        text: 'Такого пользователя нет: он удалён или адрес неверный.',
        chrome: _chrome(session),
        backHref: adminUsersPath,
        backLabel: 'К пользователям',
      ),
    );
  }
}
