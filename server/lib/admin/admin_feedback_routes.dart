import 'package:logging/logging.dart';
import 'package:shared/shared.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'admin_feedback_pages.dart';
import 'admin_feedback_store.dart';
import 'admin_http.dart';
import 'admin_log_store.dart';
import 'admin_pages.dart';
import 'admin_panel.dart';
import 'admin_sessions.dart';

final _log = Logger('admin');

const int feedbackMaxImages = 3;

class AdminFeedbackRoutes {
  AdminFeedbackRoutes(this.panel) : store = AdminFeedbackStore(panel.db);

  final AdminPanel panel;
  final AdminFeedbackStore store;

  void addRoutes(Router router) {
    router
      ..get(adminPath, panel.page(_list))
      ..get('/admin/feedback/<id>', panel.page(_card))
      ..get(
        '/admin/feedback/<id>/image/<n>',
        panel.page(_image, logPage: false),
      )
      ..get('/admin/feedback/<id>/log', panel.page(_download, logPage: false))
      ..post('/admin/feedback/<id>/note', panel.action(_note))
      ..post('/admin/feedback/<id>/close', panel.action(_close))
      ..post('/admin/feedback/<id>/reopen', panel.action(_reopen))
      ..get('/admin/feedback/<id>/delete', panel.page(_deleteConfirm))
      ..post('/admin/feedback/<id>/delete', panel.action(_delete));
  }

  AdminChrome _chrome(AdminSession session) =>
      AdminChrome(csrf: session.csrf, section: AdminSection.feedback);

  Future<Response> _list(
    Request request,
    AdminSession session,
    String ip,
  ) async {
    final query = adminQuery(request);
    final filter = FeedbackFilter.parse(query['status']);
    final page = adminPageNumber(query['page']);
    final list = await store.list(filter, page: page);
    _log.fine(
      'admin feedback list filter=${filter.code} page=$page/${list.pages} '
      'shown=${list.rows.length} total=${list.total}',
    );
    return adminHtml(
      200,
      renderFeedbackList(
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
      AdminAction.feedbackView,
      at: panel.now(),
      ip: ip,
      objectId: card.id,
    );
    _log.fine(
      'admin feedback card id=${card.id} closed=${card.closed} '
      'images=${card.images.length} logsBytes=${card.logsBytes ?? 0} '
      'logsCut=${card.logsCut} note=${card.note == null ? 'empty' : 'set'}',
    );
    return adminHtml(
      200,
      renderFeedbackCard(
        card,
        chrome: _chrome(session),
        notice: adminQuery(request)['done'],
      ),
    );
  }

  Future<Response> _image(
    Request request,
    AdminSession session,
    String ip,
  ) async {
    final sw = Stopwatch()..start();
    final id = _id(request);
    final n = int.tryParse(request.params['n'] ?? '');
    final bytes = id == null || n == null || n < 1 || n > feedbackMaxImages
        ? null
        : await store.image(id, n - 1);
    if (bytes == null) return _notFound(request, session);
    _log.info(
      'admin action=image id=$id n=$n bytes=${bytes.length} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return Response(
      200,
      body: bytes,
      headers: {
        ...adminSecurityHeaders,
        'content-type': 'image/webp',
        'content-length': '${bytes.length}',
      },
    );
  }

  Future<Response> _download(
    Request request,
    AdminSession session,
    String ip,
  ) async {
    final sw = Stopwatch()..start();
    final id = _id(request);
    final found = id == null ? null : await store.logs(id);
    final logs = found?.logs;
    if (id == null || logs == null) {
      if (found?.found ?? false) {
        _log.info('admin feedback log download id=$id: no log attached → 404');
      }
      return _notFound(request, session);
    }
    await panel.adminLog.write(
      AdminAction.feedbackLogDownload,
      at: panel.now(),
      ip: ip,
      objectId: id,
    );
    final body = utf8Bytes(logs);
    _log.info(
      'admin action=download id=$id bytes=${body.length} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return Response(
      200,
      body: body,
      headers: {
        ...adminSecurityHeaders,
        'content-type': 'text/plain; charset=utf-8',
        'content-disposition':
            'attachment; filename="${feedbackLogFileName(id)}"',
        'content-length': '${body.length}',
      },
    );
  }

  Future<Response> _note(
    Request request,
    AdminSession session,
    Map<String, String> form,
    String ip,
  ) async {
    final sw = Stopwatch()..start();
    final id = _id(request);
    if (id == null) return _notFound(request, session);
    final note = (form['note'] ?? '').replaceAll('\r\n', '\n').trim();
    final chars = textLength(note);
    if (chars > adminNoteMaxLength) {
      final card = await store.card(id);
      if (card == null) return _notFound(request, session);
      _log.warning(
        'admin note rejected id=$id chars=$chars max=$adminNoteMaxLength '
        '→ 400, card shown again with the draft',
      );
      return adminHtml(
        400,
        renderFeedbackCard(
          card,
          chrome: _chrome(session),
          noteError:
              'Заметка длиннее $adminNoteMaxLength символов ($chars). '
              'Сократи и сохрани ещё раз.',
          noteDraft: note,
        ),
      );
    }
    final saved = await store.setNote(id, note.isEmpty ? null : note);
    if (!saved) return _notFound(request, session);
    await panel.adminLog.write(
      AdminAction.feedbackNote,
      at: panel.now(),
      ip: ip,
      objectId: id,
    );
    _log.info(
      'admin action=note id=$id chars=$chars cleared=${note.isEmpty} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return adminRedirect('${feedbackPath(id)}?done=note');
  }

  Future<Response> _close(
    Request request,
    AdminSession session,
    Map<String, String> form,
    String ip,
  ) => _setClosed(request, session, ip, closed: true);

  Future<Response> _reopen(
    Request request,
    AdminSession session,
    Map<String, String> form,
    String ip,
  ) => _setClosed(request, session, ip, closed: false);

  Future<Response> _setClosed(
    Request request,
    AdminSession session,
    String ip, {
    required bool closed,
  }) async {
    final sw = Stopwatch()..start();
    final id = _id(request);
    final done =
        id != null &&
        await store.setClosed(id, closed: closed, at: panel.now());
    if (!done) return _notFound(request, session);
    await panel.adminLog.write(
      closed ? AdminAction.feedbackClose : AdminAction.feedbackReopen,
      at: panel.now(),
      ip: ip,
      objectId: id,
    );
    _log.info(
      'admin action=${closed ? 'close' : 'reopen'} id=$id '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return adminRedirect(
      '${feedbackPath(id)}?done=${closed ? 'closed' : 'reopened'}',
    );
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
      renderFeedbackDeleteConfirm(card, chrome: _chrome(session)),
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
    final images = id == null ? null : await store.delete(id);
    if (images == null) return _notFound(request, session);
    await panel.adminLog.write(
      AdminAction.feedbackDelete,
      at: panel.now(),
      ip: ip,
      objectId: id,
    );
    _log.info(
      'admin action=delete id=$id images=$images '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return adminRedirect('$adminPath?done=deleted');
  }

  String? _id(Request request) {
    final id = request.params['id'];
    return id != null && isUuid(id) ? id.toLowerCase() : null;
  }

  Response _notFound(Request request, AdminSession session) {
    _log.info(
      'admin feedback not found ${request.method} '
      '${logSafeHeader(request.requestedUri.path)} → 404',
    );
    return adminHtml(
      404,
      renderAdminMessage(
        title: 'Обращение не найдено',
        text: 'Такого обращения нет: оно удалено или адрес неверный.',
        chrome: _chrome(session),
      ),
    );
  }
}
