package dev.example.legado_cross

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/**
 * 整本下载前台保活服务。
 *
 * 只负责保活与进度通知；下载调度、章节抓取和缓存写入全部在 Dart 侧完成，
 * 服务本身不联网也不读写文件。进程被杀时服务随之结束（START_NOT_STICKY
 * 不自动重启），Dart 侧恢复后按已缓存章节续传。
 *
 * 同一时间可有多本书下载：任务表按 bookId 维护；只有一条通知，单本时展示
 * 书名与进度，多本时展示汇总进度。
 */
class ReaderDownloadService : Service() {
    private var notificationManager: NotificationManager? = null
    private var foregroundStarted = false

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        ensureChannel()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val snapshot = snapshotTasks()
        // startForegroundService 之后必须尽快调用 startForeground，否则系统判 ANR；
        // 任务刚被 stop 清空时也先转前台再立即退出。
        if (!startForegroundCompat(buildNotification(snapshot))) {
            // 系统拒绝前台化（权限被撤、类型或配额受限等）：退出服务，不让异常抛到主线程。
            stopSelf()
            if (activeInstance === this) activeInstance = null
            return START_NOT_STICKY
        }
        if (snapshot.isEmpty()) {
            stopForegroundCompat()
            stopSelf()
            if (activeInstance === this) activeInstance = null
        }
        // 不粘性重启：进程被杀后下载停止，由 Dart 侧恢复后按缓存续传。
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        foregroundStarted = false
        if (activeInstance === this) activeInstance = null
        super.onDestroy()
    }

    /** 启动 / 更新 / 停止任务后刷新通知；任务表为空时退出前台并停止服务。 */
    private fun refreshNotification() {
        if (!foregroundStarted) return
        val snapshot = snapshotTasks()
        if (snapshot.isEmpty()) {
            stopForegroundCompat()
            stopSelf()
            if (activeInstance === this) activeInstance = null
            return
        }
        try {
            notificationManager?.notify(NOTIFICATION_ID, buildNotification(snapshot))
        } catch (e: Exception) {
            // 通知更新失败（权限被撤回等）不影响前台保活与 Dart 侧下载。
        }
    }

    private fun startForegroundCompat(notification: Notification): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            foregroundStarted = true
            true
        } catch (e: Exception) {
            // 前台化被系统拒绝时安全失败：通知能力缺失，不影响 Dart 侧下载调度。
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun stopForegroundCompat() {
        foregroundStarted = false
        stopForeground(true)
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = notificationManager ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            CHANNEL_NAME,
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = CHANNEL_DESCRIPTION
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(tasks: List<DownloadTask>): Notification {
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_reader_download)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setPriority(NotificationCompat.PRIORITY_LOW)

        if (tasks.isEmpty()) {
            builder
                .setContentTitle(DEFAULT_TITLE)
                .setContentText("正在准备章节…")
                .setProgress(0, 0, true)
        } else if (tasks.size == 1) {
            val task = tasks[0]
            val label = task.title.ifEmpty { DEFAULT_TITLE }
            builder
                .setContentTitle(if (label == DEFAULT_TITLE) "整本下载中" else "正在下载《$label》")
                .setContentText(progressText(task.done, task.total))
                .setProgress(task.total.coerceAtLeast(0), task.done, task.total <= 0)
        } else {
            val total = tasks.sumOf { it.total }
            val done = tasks.sumOf { it.done }
            builder
                .setContentTitle("正在下载 ${tasks.size} 本书")
                .setContentText(progressText(done, total))
                .setProgress(total.coerceAtLeast(0), done, total <= 0)
        }
        contentIntent()?.let { builder.setContentIntent(it) }
        return builder.build()
    }

    private fun progressText(done: Int, total: Int): String =
        if (total > 0) "已缓存 $done/$total 章" else "正在准备章节…"

    /** 点击通知回到应用主界面。 */
    private fun contentIntent(): PendingIntent? {
        return try {
            val intent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            PendingIntent.getActivity(this, 0, intent, pendingFlags)
        } catch (e: Exception) {
            null
        }
    }

    /** 单本书的下载通知状态（书名、总章节数、已缓存章节数）。 */
    private data class DownloadTask(
        val title: String,
        val total: Int,
        val done: Int,
    )

    companion object {
        private const val CHANNEL_ID = "reader_download"
        private const val CHANNEL_NAME = "整本下载"
        private const val CHANNEL_DESCRIPTION = "整本下载进行中的前台保活通知"
        private const val NOTIFICATION_ID = 1001
        private const val DEFAULT_TITLE = "整本下载"
        private const val MAX_TITLE_LENGTH = 60

        private val tasksLock = Any()

        /** bookId → 任务；更新时移到末尾，便于多本时取最近更新的任务。 */
        private val tasks = LinkedHashMap<String, DownloadTask>()

        /** 当前存活的 Service 实例（通道回调与生命周期都在主线程）。 */
        private var activeInstance: ReaderDownloadService? = null

        /**
         * 启动（或更新已有任务的）前台保活通知；必要时拉起服务。
         *
         * @return 服务已运行或已发出启动请求返回 true；系统拒绝等返回 false。
         */
        fun start(
            context: Context,
            bookId: String,
            title: String,
            total: Int,
            done: Int = 0,
        ): Boolean = applyTask(context, bookId, title, total, done, ensureService = true)

        /** 更新某本书的进度并刷新通知；服务未运行时不主动拉起。 */
        fun updateProgress(
            context: Context,
            bookId: String,
            title: String,
            total: Int,
            done: Int,
        ): Boolean = applyTask(context, bookId, title, total, done, ensureService = false)

        /** 移除某本书的任务；没有剩余任务时停止前台并退出服务。 */
        fun stop(bookId: String): Boolean {
            if (bookId.isEmpty()) return false
            synchronized(tasksLock) { tasks.remove(bookId) }
            activeInstance?.refreshNotification()
            return true
        }

        /** 清理全部任务与前台通知（Activity 销毁导致 Dart 侧下载结束时调用）。 */
        fun stopAll() {
            synchronized(tasksLock) { tasks.clear() }
            activeInstance?.refreshNotification()
        }

        private fun applyTask(
            context: Context,
            bookId: String,
            title: String,
            total: Int,
            done: Int,
            ensureService: Boolean,
        ): Boolean {
            if (bookId.isEmpty()) return false
            val normalizedTotal = total.coerceAtLeast(0)
            val normalizedDone = if (normalizedTotal > 0) {
                done.coerceIn(0, normalizedTotal)
            } else {
                done.coerceAtLeast(0)
            }
            val normalizedTitle = title.trim().take(MAX_TITLE_LENGTH)
            synchronized(tasksLock) {
                val existing = tasks.remove(bookId)
                tasks[bookId] = DownloadTask(
                    title = normalizedTitle.ifEmpty { existing?.title ?: "" },
                    total = normalizedTotal,
                    done = normalizedDone,
                )
            }
            val service = activeInstance
            if (service != null) {
                // 服务已在运行（或正由待执行的 onStartCommand 启动）：直接刷新，
                // 不再重复 startForegroundService，避开 Android 12+ 后台启动限制。
                service.refreshNotification()
                return true
            }
            if (!ensureService) return true
            return startServiceSafely(context)
        }

        private fun startServiceSafely(context: Context): Boolean {
            return try {
                val intent = Intent(context, ReaderDownloadService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                true
            } catch (e: Exception) {
                // Android 12+ 后台启动前台服务被系统拒绝等：通知能力缺失，不影响下载。
                false
            }
        }

        private fun snapshotTasks(): List<DownloadTask> =
            synchronized(tasksLock) { tasks.values.toList() }
    }
}
