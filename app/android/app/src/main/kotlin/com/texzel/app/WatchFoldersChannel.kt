package com.texzel.app

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.database.ContentObserver
import android.net.Uri
import android.os.BatteryManager
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/**
 * The `com.texzel.app/watchFolders` channel: the folders the owner named for the Texzel
 * server to import from. It lists a folder, reads a file in ranges, moves a finished original
 * into the folder's `imported` subfolder and tells Dart when a folder changed. Which files to
 * take, when, and what to send is all decided in Dart (`lib/integrations/texzel/watch/`).
 *
 * Storage Access Framework, like [FolderExportChannel], and it relies on the same persisted
 * tree grant: the picker is [FolderExportChannel]'s `pickFolder` (read and write, persisted),
 * so this channel only ever receives a tree address that was granted.
 *
 * Error codes Dart acts on: NO_ACCESS (the grant is gone, or the folder itself is: deleted, or
 * on an SD card that is not mounted). Anything else is IO.
 *
 * Never deletes an original unless it first copied it whole into `imported` (a provider that
 * cannot move), and only after checking the copy's size.
 */
class WatchFoldersChannel(private val context: Context, messenger: BinaryMessenger) {
    companion object {
        private const val TAG = "OmiWatchFolders"
        const val CHANNEL = "com.texzel.app/watchFolders"
        private const val IMPORTED = "imported"

        @Volatile
        var instance: WatchFoldersChannel? = null
    }

    private class Failure(val code: String, message: String) : Exception(message)

    private val channel = MethodChannel(messenger, CHANNEL)
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val resolver get() = context.contentResolver
    private val observers = HashMap<String, ContentObserver>()
    private val openListings = HashMap<String, android.database.Cursor>()

    init {
        instance = this
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "list" -> run(result) { list(tree(call.argument<String>("ref")!!)) }
                "stat" -> run(result) { stat(tree(call.argument<String>("ref")!!), Uri.parse(call.argument<String>("id")!!)) }
                "readRange" -> run(result) {
                    readRange(
                        tree(call.argument<String>("ref")!!),
                        Uri.parse(call.argument<String>("id")!!),
                        (call.argument<Number>("offset")!!).toLong(),
                        (call.argument<Number>("length")!!).toInt(),
                    )
                }
                "moveToImported" -> run(result) {
                    moveToImported(
                        tree(call.argument<String>("ref")!!),
                        Uri.parse(call.argument<String>("id")!!),
                        call.argument<String>("name")!!,
                    )
                    null
                }
                "observe" -> {
                    observe(Uri.parse(call.argument<String>("ref")!!))
                    result.success(null)
                }
                "unobserve" -> {
                    unobserve(call.argument<String>("ref")!!)
                    result.success(null)
                }
                "isCharging" -> result.success(isCharging())
                "schedule" -> {
                    WatchFoldersWorker.schedule(
                        context,
                        call.argument<Boolean>("enabled") ?: false,
                        call.argument<Boolean>("wifiOnly") ?: false,
                        call.argument<Boolean>("chargingOnly") ?: false,
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    // --- Dart calls back (the worker's scan, a folder that changed) -----------------------

    /**
     * Asks Dart to scan now, and answers [done] with true when it finished, false when Dart
     * had no handler yet or failed. The platform keeps the worker (and so the process) alive
     * until this answers.
     */
    fun requestScan(done: (Boolean) -> Unit) {
        main.post {
            channel.invokeMethod("scanDue", null, object : MethodChannel.Result {
                override fun success(result: Any?) = done(true)
                override fun error(code: String, message: String?, details: Any?) = done(false)
                override fun notImplemented() = done(false)
            })
        }
    }

    private fun observe(tree: Uri) {
        val key = tree.toString()
        if (observers.containsKey(key)) return
        val watcher = object : ContentObserver(main) {
            override fun onChange(selfChange: Boolean) {
                Log.d(TAG, "observer: the folder changed")
                channel.invokeMethod("changed", mapOf("ref" to key))
            }
        }
        try {
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
            resolver.registerContentObserver(children, true, watcher)
            // The system's local storage provider watches a folder only while a listing of it
            // is open (its cursor stops the FileObserver when it closes). So one stays open for
            // as long as the app watches the folder.
            val open = resolver.query(children, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID), null, null, null)
            open?.registerContentObserver(watcher)
            observers[key] = watcher
            Log.d(TAG, "observer: watching, listing open=${open != null}")
            if (open != null) openListings[key] = open
        } catch (e: Exception) {
            // A provider that does not notify: the periodic scans still find the file.
            Log.w(TAG, "cannot observe $tree: $e")
        }
    }

    private fun unobserve(ref: String) {
        observers.remove(ref)?.let { resolver.unregisterContentObserver(it) }
        openListings.remove(ref)?.close()
    }

    // --- Helpers --------------------------------------------------------------------------

    private fun run(result: MethodChannel.Result, body: () -> Any?) {
        executor.execute {
            try {
                val value = body()
                main.post { result.success(value) }
            } catch (f: Failure) {
                main.post { result.error(f.code, f.message, null) }
            } catch (e: SecurityException) {
                main.post { result.error("NO_ACCESS", e.toString(), null) }
            } catch (e: Exception) {
                Log.w(TAG, "folder operation failed: $e")
                main.post { result.error("IO", e.toString(), null) }
            }
        }
    }

    /** A tree address the app still holds a read grant for, whose folder still exists. */
    private fun tree(ref: String): Uri {
        val tree = Uri.parse(ref)
        val granted = resolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission }
        val root = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        if (!granted || !exists(root)) throw Failure("NO_ACCESS", "No access to this folder")
        return tree
    }

    private fun exists(doc: Uri): Boolean = try {
        resolver.query(doc, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID), null, null, null)
            ?.use { it.moveToFirst() } ?: false
    } catch (e: Exception) {
        false
    }

    private val columns = arrayOf(
        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
        DocumentsContract.Document.COLUMN_SIZE,
        DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        DocumentsContract.Document.COLUMN_MIME_TYPE,
    )

    private fun isDir(mime: String?) = mime == DocumentsContract.Document.MIME_TYPE_DIR

    /** The files directly inside the folder (not its subfolders, so `imported` is never listed). */
    private fun list(tree: Uri): List<Map<String, Any>> {
        val listing = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val out = mutableListOf<Map<String, Any>>()
        resolver.query(listing, columns, null, null, null)?.use {
            while (it.moveToNext()) {
                if (isDir(it.getString(4))) continue
                val name = it.getString(1) ?: continue
                out += mapOf(
                    "id" to DocumentsContract.buildDocumentUriUsingTree(tree, it.getString(0)).toString(),
                    "name" to name,
                    "size" to (if (it.isNull(2)) 0L else it.getLong(2)),
                    "modified" to (if (it.isNull(3)) 0L else it.getLong(3)),
                )
            }
        }
        return out
    }

    private fun stat(tree: Uri, doc: Uri): Map<String, Any>? {
        resolver.query(doc, columns, null, null, null)?.use {
            if (!it.moveToFirst()) return null
            return mapOf(
                "size" to (if (it.isNull(2)) 0L else it.getLong(2)),
                "modified" to (if (it.isNull(3)) 0L else it.getLong(3)),
            )
        }
        return null
    }

    /** [length] bytes from [offset], fewer at the end of the file. */
    private fun readRange(tree: Uri, doc: Uri, offset: Long, length: Int): ByteArray {
        val buffer = ByteBuffer.allocate(length)
        try {
            resolver.openFileDescriptor(doc, "r")?.use { fd ->
                FileInputStream(fd.fileDescriptor).use { stream ->
                    val ch = stream.channel
                    ch.position(offset)
                    while (buffer.hasRemaining() && ch.read(buffer) >= 0) { /* fill */ }
                }
            } ?: throw IOException("Could not open the file")
        } catch (e: IOException) {
            // A provider whose descriptor cannot seek (some cloud folders): read the stream.
            buffer.clear()
            resolver.openInputStream(doc)?.use { stream ->
                var skipped = 0L
                while (skipped < offset) {
                    val n = stream.skip(offset - skipped)
                    if (n <= 0) break
                    skipped += n
                }
                val bytes = ByteArray(length)
                var read = 0
                while (read < length) {
                    val n = stream.read(bytes, read, length - read)
                    if (n < 0) break
                    read += n
                }
                buffer.put(bytes, 0, read)
            } ?: throw IOException("Could not open the file")
        }
        return buffer.array().copyOf(buffer.position())
    }

    // --- Moving the original ---------------------------------------------------------------

    private fun children(parent: Uri, tree: Uri): List<Triple<Uri, String, Boolean>> {
        val parentId = DocumentsContract.getDocumentId(parent)
        val listing = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
        val out = mutableListOf<Triple<Uri, String, Boolean>>()
        resolver.query(listing, columns, null, null, null)?.use {
            while (it.moveToNext()) {
                val name = it.getString(1) ?: continue
                out += Triple(DocumentsContract.buildDocumentUriUsingTree(tree, it.getString(0)), name, isDir(it.getString(4)))
            }
        }
        return out
    }

    private fun uniqueName(taken: Set<String>, desired: String): String {
        if (desired.lowercase() !in taken) return desired
        val dot = desired.lastIndexOf('.')
        val stem = if (dot > 0) desired.substring(0, dot) else desired
        val ext = if (dot > 0) desired.substring(dot) else ""
        for (n in 1..9999) {
            val candidate = "$stem-$n$ext"
            if (candidate.lowercase() !in taken) return candidate
        }
        throw IOException("No free name for $desired")
    }

    /**
     * Moves [doc] into the folder's `imported` subfolder (made when missing), a taken name
     * getting `-1`, `-2`. A provider that can move does; any other copies the file whole,
     * checks the copy's size, and only then removes the original.
     */
    private fun moveToImported(tree: Uri, doc: Uri, name: String) {
        val root = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val existing = children(root, tree).firstOrNull { it.third && it.second.equals(IMPORTED, ignoreCase = true) }
        val target = existing?.first
            ?: DocumentsContract.createDocument(resolver, root, DocumentsContract.Document.MIME_TYPE_DIR, IMPORTED)
            ?: throw IOException("The folder refused a new subfolder")
        val taken = children(target, tree).map { it.second.lowercase() }.toSet()
        val finalName = uniqueName(taken, name)

        if (finalName == name) {
            try {
                if (DocumentsContract.moveDocument(resolver, doc, root, target) != null) return
            } catch (e: Exception) {
                Log.w(TAG, "provider cannot move $doc, copying: $e")
            }
        }

        val size = stat(tree, doc)?.get("size") as? Long ?: -1L
        val mime = resolver.getType(doc) ?: "application/octet-stream"
        val copy = DocumentsContract.createDocument(resolver, target, mime, finalName)
            ?: throw IOException("The imported folder refused a new file")
        try {
            resolver.openInputStream(doc)?.use { input ->
                resolver.openOutputStream(copy, "w")?.use { out -> input.copyTo(out, 256 * 1024) }
                    ?: throw IOException("Could not write the copy")
            } ?: throw IOException("Could not open the original")
            val copied = stat(tree, copy)?.get("size") as? Long ?: -2L
            if (size >= 0 && copied != size) throw IOException("The copy is not the same size")
        } catch (e: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, copy) }
            throw e
        }
        DocumentsContract.deleteDocument(resolver, doc)
    }

    private fun isCharging(): Boolean {
        val status = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        return (status?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0
    }
}
