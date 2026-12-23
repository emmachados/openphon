package app.openphon.openphon

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.Settings
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    /** The file being saved and the call that waits for it. */
    private var pendingSave: Pair<File, MethodChannel.Result>? = null

    /** When the save dialog was last opened. */
    private var saveStarted = 0L

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.openphon/storage")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestNotifications" -> {
                        if (Build.VERSION.SDK_INT >= 33) {
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
                        }
                        result.success(null)
                    }
                    "updateRecordingNotification" -> {
                        updateNotification(call.arguments as String)
                        result.success(null)
                    }
                    "openAppSettings" -> {
                        startActivity(
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.fromParts("package", packageName, null),
                            )
                        )
                        result.success(null)
                    }
                    "saveDocument" -> saveDocument(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    /** The recorder's notification is the only one of the app. */
    private fun updateNotification(text: String) {
        val manager = getSystemService(NotificationManager::class.java)
        val shown = manager.activeNotifications.firstOrNull() ?: return
        val changed = Notification.Builder.recoverBuilder(this, shown.notification)
            .setContentText(text)
            .build()
        manager.notify(shown.id, changed)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        saveStarted = savedInstanceState?.getLong(SAVE_STARTED) ?: 0
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putLong(SAVE_STARTED, saveStarted)
    }

    /**
     * Asks where to save a file of the app. Answers with its new name, or
     * null if the user cancelled.
     */
    private fun saveDocument(call: MethodCall, result: MethodChannel.Result) {
        if (pendingSave != null) {
            result.error("busy", "Another file is being saved.", null)
            return
        }
        val name = call.argument<String>("name")!!
        // Android keeps an extension only with its own type or, when it knows
        // none, as for TextGrid, with the general one.
        val type = MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(File(name).extension.lowercase())
            ?: "application/octet-stream"
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(type)
            .putExtra(Intent.EXTRA_TITLE, name)
        pendingSave = Pair(File(call.argument<String>("path")!!), result)
        saveStarted = System.currentTimeMillis()
        try {
            startActivityForResult(intent, SAVE_DOCUMENT)
        } catch (e: RuntimeException) {
            pendingSave = null
            result.error("save_failed", e.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != SAVE_DOCUMENT) return
        val pending = pendingSave
        pendingSave = null
        val target = data?.data
        if (resultCode != RESULT_OK || target == null) {
            pending?.second?.success(null)
            return
        }
        thread {
            if (pending == null) {
                // The app was closed behind the dialog.
                if (isNew(target)) delete(target)
                return@thread
            }
            val (source, result) = pending
            val saved = runCatching {
                save(source, target)
                nameOf(target) ?: source.name
            }
            runOnUiThread {
                saved.fold(result::success) { result.error("save_failed", it.message, null) }
            }
        }
    }

    /** Writes [source] to [target], or leaves things as they were. */
    private fun save(source: File, target: Uri) {
        val previous =
            if (isNew(target)) null else File(source.parentFile, "previous_contents")
        if (previous != null) {
            val input = contentResolver.openInputStream(target) ?: throw unwritable()
            input.use { from -> previous.outputStream().use { from.copyTo(it) } }
        }
        try {
            write(source, target)
        } catch (e: Exception) {
            if (previous == null) delete(target) else runCatching { write(previous, target) }
            throw e
        } finally {
            previous?.delete()
        }
    }

    private fun write(source: File, target: Uri) {
        val document = contentResolver.openFileDescriptor(target, "wt") ?: throw unwritable()
        ParcelFileDescriptor.AutoCloseOutputStream(document).use { output ->
            source.inputStream().use { it.copyTo(output) }
            // A full card may be reported only here.
            try {
                Os.fsync(output.fd)
            } catch (e: ErrnoException) {
                // Not supported for documents in the cloud.
                if (e.errno != OsConstants.EINVAL) throw e
            }
        }
    }

    private fun unwritable() = IOException("The chosen file cannot be written.")

    private fun delete(target: Uri) {
        runCatching { DocumentsContract.deleteDocument(contentResolver, target) }
    }

    private fun nameOf(target: Uri): String? = runCatching {
        val columns = arrayOf(Document.COLUMN_DISPLAY_NAME)
        contentResolver.query(target, columns, null, null, null)!!.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull()

    /** Whether [target] is an empty file just created by the save dialog. */
    private fun isNew(target: Uri): Boolean = runCatching {
        val columns = arrayOf(Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED)
        contentResolver.query(target, columns, null, null, null)!!.use {
            // Some cards keep times in steps of two seconds.
            it.moveToFirst() && !it.isNull(0) && it.getLong(0) == 0L &&
                it.getLong(1) >= saveStarted - 2000
        }
    }.getOrDefault(false)

    private companion object {
        const val SAVE_DOCUMENT = 0x5344
        const val SAVE_STARTED = "saveStarted"
    }
}
