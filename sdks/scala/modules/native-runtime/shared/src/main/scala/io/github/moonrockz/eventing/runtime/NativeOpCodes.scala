package io.github.moonrockz.eventing.runtime

object NativeOpCodes:
  final val WireVersion: Int = 1

  // Status codes
  final val StatusOk: Int = 0
  final val ErrInvalidArg: Int = -1
  final val ErrSessionClosed: Int = -2
  final val ErrOom: Int = -3
  final val ErrRuntimeInit: Int = -4

  // Event kinds
  final val EventResponse: Int = 1
  final val EventSqliteProjInvoke: Int = 2
  final val EventPgProjInvoke: Int = 3
  final val EventShutdown: Int = 4

  // Core / Lifecycle (1..99)
  final val OpCoreValidatePrimitive: Int = 1
  final val OpHandleClose: Int = 2

  // JSONL Adapter (100..199)
  final val OpJsonlOpen: Int = 100
  final val OpJsonlClose: Int = 101
  final val OpJsonlIsClosed: Int = 102
  final val OpJsonlAppend: Int = 103
  final val OpJsonlReadStream: Int = 104
  final val OpJsonlReadAll: Int = 105
  final val OpJsonlStreamVersion: Int = 106
  final val OpJsonlCheckpointLoad: Int = 107
  final val OpJsonlCheckpointSave: Int = 108
  final val OpJsonlSnapshotLoad: Int = 109
  final val OpJsonlSnapshotSave: Int = 110

  // SQLite Adapter (200..299)
  final val OpSqliteOpen: Int = 200
  final val OpSqliteClose: Int = 201
  final val OpSqliteIsClosed: Int = 202
  final val OpSqliteExecute: Int = 203
  final val OpSqliteQuery: Int = 204
  final val OpSqliteQueryOne: Int = 205
  final val OpSqliteAppend: Int = 206
  final val OpSqliteReadStream: Int = 207
  final val OpSqliteReadAll: Int = 208
  final val OpSqliteStreamVersion: Int = 209
  final val OpSqliteCheckpointLoad: Int = 210
  final val OpSqliteCheckpointSave: Int = 211
  final val OpSqliteSnapshotLoad: Int = 212
  final val OpSqliteSnapshotSave: Int = 213
  final val OpSqliteTxExecute: Int = 220
  final val OpSqliteTxQuery: Int = 221
  final val OpSqliteTxQueryOne: Int = 222
  final val OpSqliteProjComplete: Int = 223

  // PostgreSQL Adapter (300..399)
  final val OpPgPoolOpen: Int = 300
  final val OpPgPoolClose: Int = 301
  final val OpPgPoolStats: Int = 302
  final val OpPgPoolExecute: Int = 303
  final val OpPgPoolQuery: Int = 304
  final val OpPgEnsureSchema: Int = 305
  final val OpPgEnsureLayout: Int = 306
  final val OpPgStoreOpen: Int = 310
  final val OpPgAppend: Int = 311
  final val OpPgReadStream: Int = 312
  final val OpPgReadAll: Int = 313
  final val OpPgStreamVersion: Int = 314
  final val OpPgArchiveStream: Int = 315
  final val OpPgIsStreamArchived: Int = 316
  final val OpPgWithTransaction: Int = 317
  final val OpPgReadAllWithSnapshot: Int = 318
  final val OpPgGapStep: Int = 319
  final val OpPgCheckpointLoad: Int = 320
  final val OpPgCheckpointSave: Int = 321
  final val OpPgSnapshotLoad: Int = 322
  final val OpPgSnapshotSave: Int = 323
  final val OpPgTxExecute: Int = 330
  final val OpPgTxQuery: Int = 331
  final val OpPgTxQueryOne: Int = 332
  final val OpPgTxAppend: Int = 333
  final val OpPgTxLoadCheckpoint: Int = 334
  final val OpPgTxSaveCheckpoint: Int = 335
  final val OpPgProjComplete: Int = 336
  final val OpPgListenerConnect: Int = 340
  final val OpPgListenerNext: Int = 341
  final val OpPgListenerIsClosed: Int = 342
  final val OpPgListenerClose: Int = 343
  final val OpPgLeaderTryAcquire: Int = 350
  final val OpPgLeaseVerifyHeld: Int = 351
  final val OpPgLeaseRelease: Int = 352
  final val OpPgLeaseIsReleased: Int = 353
  final val OpPgLeaseClose: Int = 354
