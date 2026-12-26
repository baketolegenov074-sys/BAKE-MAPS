package com.bakemaps.bake_maps

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import java.io.File
import androidx.documentfile.provider.DocumentFile

/**
 * Read-only bridge for the standard BAKE MAPS app.
 * The ADMIN app owns the persisted SAF permission and remains the only writer.
 */
class SharedEditsProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle? {
        if (method != "readSharedEdits") return super.call(method, arg, extras)
        val ctx = context ?: return Bundle()
        return try {
            val raw = ctx.getSharedPreferences("bake_maps_shared", Context.MODE_PRIVATE)
                .getString("tree_uri", null)
            val root = raw?.let { DocumentFile.fromTreeUri(ctx, Uri.parse(it)) }
                ?: return Bundle()
            val file = root.findFile("changes.geojson")
            val json = if (file != null && file.isFile) {
                ctx.contentResolver.openInputStream(file.uri)?.bufferedReader()?.use { it.readText() }
                    ?: """{"type":"FeatureCollection","features":[]}"""
            } else """{"type":"FeatureCollection","features":[]}"""
            Bundle().apply { putString("json", json) }
        } catch (_: Exception) {
            Bundle()
        }
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw java.io.FileNotFoundException("Read-only shared files")
        val ctx = context ?: throw java.io.FileNotFoundException("Provider unavailable")
        if (uri.lastPathSegment == "addresses.db") {
            val raw = ctx.getSharedPreferences("bake_maps_shared", Context.MODE_PRIVATE)
                .getString("tree_uri", null)
                ?: throw java.io.FileNotFoundException("ADMIN shared folder is not selected")
            val root = DocumentFile.fromTreeUri(ctx, Uri.parse(raw))
                ?: throw java.io.FileNotFoundException("ADMIN shared folder is unavailable")
            val database = root.findFile("addresses.db")
                ?.takeIf { it.isFile && it.length() > 0L }
                ?: throw java.io.FileNotFoundException("addresses.db is not present in ADMIN folder")
            val pipe = ParcelFileDescriptor.createPipe()
            Thread {
                try {
                    ctx.contentResolver.openInputStream(database.uri)?.use { input ->
                        ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { output ->
                            input.copyTo(output, 1024 * 1024)
                        }
                    } ?: throw java.io.FileNotFoundException("Cannot read addresses.db")
                } catch (_: Exception) {
                    try { pipe[1].close() } catch (_: Exception) {}
                }
            }.start()
            return pipe[0]
        }
        if (uri.lastPathSegment != "kazakhstan.pmtiles") {
            throw java.io.FileNotFoundException("Unsupported shared file")
        }
        val rawPath = ctx.getSharedPreferences("bake_maps_shared", Context.MODE_PRIVATE)
            .getString("admin_pmtiles_path", null)
            ?: throw java.io.FileNotFoundException("ADMIN has not published Kazakhstan PMTiles")
        val archive = File(rawPath).canonicalFile
        val appRoot = File(ctx.applicationInfo.dataDir).canonicalFile
        if (!archive.path.startsWith(appRoot.path + File.separator) ||
            !archive.isFile || archive.length() <= 0L) {
            throw java.io.FileNotFoundException("ADMIN PMTiles archive is unavailable")
        }
        return ParcelFileDescriptor.open(archive, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun getType(uri: Uri): String? = when (uri.lastPathSegment) {
        "kazakhstan.pmtiles" -> "application/octet-stream"
        "addresses.db" -> "application/vnd.sqlite3"
        else -> "application/geo+json"
    }
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
}
