import '../admin/admin_log_store.dart';
import '../client_errors/client_error_store.dart';
import '../db/database.dart';
import '../feedback/feedback_store.dart';
import 'admin_log_cleanup.dart';
import 'client_errors_cleanup.dart';
import 'daily_jobs.dart';
import 'feedback_cleanup.dart';
import 'invites_cleanup.dart';
import 'sessions_cleanup.dart';

List<DailyJob> dailyJobList(
  Database db, {
  DateTime Function() now = DateTime.now,
}) => [
  AdminLogCleanup(store: AdminLogStore(db), now: now).job,
  ClientErrorsCleanup(store: ClientErrorStore(db), now: now).job,
  FeedbackCleanup(store: FeedbackStore(db), now: now).job,
  InvitesCleanup(db: db, now: now).job,
  SessionsCleanup(db: db, now: now).job,
];
