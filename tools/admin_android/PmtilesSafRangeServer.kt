package com.bakemaps.bake_maps

import android.content.ContentResolver
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Experimental SAF -> loopback HTTP byte-range bridge for MapLibre PMTiles.
 *
 * The selected document is never copied. The provider must expose a seekable
 * file descriptor; pipe-backed/cloud-only documents are rejected.
 */
class PmtilesSafRangeServer private constructor(
    private val resolver: ContentResolver?,
    private val documentUri: Uri?,
    private val localFile: File?
) : AutoCloseable {
    constructor(resolver: ContentResolver, documentUri: Uri) : this(resolver, documentUri, null)
    constructor(localFile: File) : this(null, null, localFile)
    private val stopped = AtomicBoolean(false)
    private var serverSocket: ServerSocket? = null
    private var descriptor: ParcelFileDescriptor? = null
    // Keep the stream alive for the entire HTTP server lifetime. FileChannel alone
    // does not reliably retain its FileInputStream owner on Android; its finalizer
    // could close the shared descriptor and leave the map with edits but no tiles.
    private var inputStream: FileInputStream? = null
    private var channel: FileChannel? = null
    private var worker: Thread? = null
    private var fileLength: Long = -1L

    @Synchronized
    @Throws(IOException::class)
    fun start(): String {
        check(serverSocket == null) { "Server already started" }

        val pfd = if (localFile == null) {
            val uri = documentUri ?: throw IOException("Selected SAF document URI is missing")
            resolver?.openFileDescriptor(uri, "r")
                ?: throw IOException("SAF provider did not open the selected file")
        } else null
        try {
            val input = if (localFile != null) {
                if (!localFile.isFile || localFile.length() <= 0L) {
                    throw IOException("Local PMTiles file is missing or empty")
                }
                FileInputStream(localFile)
            } else {
                FileInputStream(pfd!!.fileDescriptor)
            }
            val fileChannel = input.channel
            val length = fileChannel.size()
            if (length <= 0L) throw IOException("Selected file is empty or not seekable")
            // Force a positional operation now so unsupported descriptors fail early.
            fileChannel.position(0L)

            val loopback = InetAddress.getByName("127.0.0.1")
            val socket = ServerSocket(0, 8, loopback)
            descriptor = pfd
            inputStream = input
            channel = fileChannel
            fileLength = length
            serverSocket = socket
            worker = Thread({ acceptLoop(socket) }, "BakePmtilesRange").apply {
                isDaemon = true
                start()
            }
            return "pmtiles://http://127.0.0.1:${socket.localPort}/kazakhstan.pmtiles"
        } catch (error: Exception) {
            pfd?.close()
            throw error
        }
    }

    private fun acceptLoop(socket: ServerSocket) {
        while (!stopped.get()) {
            try {
                val client = socket.accept()
                client.soTimeout = 15_000
                Thread({ handle(client) }, "BakePmtilesRequest").apply {
                    isDaemon = true
                    start()
                }
            } catch (_: IOException) {
                if (!stopped.get()) close()
            }
        }
    }

    private fun handle(socket: Socket) {
        socket.use { client ->
            try {
                val input = BufferedInputStream(client.getInputStream())
                val requestLine = readLine(input) ?: return
                val parts = requestLine.split(' ')
                if (parts.size < 2) {
                    respond(client, 400, "Bad Request", "Connection: close\r\n")
                    return
                }
                val method = parts[0].uppercase(Locale.ROOT)
                if (method != "GET" && method != "HEAD") {
                    respond(client, 405, "Method Not Allowed", "Allow: GET, HEAD\r\n")
                    return
                }

                var rangeHeader: String? = null
                while (true) {
                    val line = readLine(input) ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon > 0 && line.substring(0, colon).equals("Range", true)) {
                        rangeHeader = line.substring(colon + 1).trim()
                    }
                }

                val fileChannel = channel ?: throw IOException("Server is closed")
                val range = parseRange(rangeHeader, fileLength)
                if (rangeHeader != null && range == null) {
                    val headers = "Content-Range: bytes */$fileLength\r\nAccept-Ranges: bytes\r\n"
                    respond(client, 416, "Range Not Satisfiable", headers)
                    return
                }

                val start = range?.first ?: 0L
                val end = range?.last ?: (fileLength - 1L)
                val count = end - start + 1L
                val status = if (range == null) 200 else 206
                val reason = if (status == 200) "OK" else "Partial Content"
                val headers = buildString {
                    append("Content-Type: application/octet-stream\r\n")
                    append("Accept-Ranges: bytes\r\n")
                    append("Content-Length: $count\r\n")
                    if (status == 206) append("Content-Range: bytes $start-$end/$fileLength\r\n")
                    append("Connection: close\r\n")
                }
                val output = client.getOutputStream()
                output.write("HTTP/1.1 $status $reason\r\n$headers\r\n".toByteArray(Charsets.US_ASCII))
                output.flush()
                if (method == "HEAD") return

                // Synchronize seek + read: FileChannel.position is shared by requests.
                synchronized(fileChannel) {
                    fileChannel.position(start)
                    val buffer = ByteBuffer.allocate(64 * 1024)
                    var remaining = count
                    while (remaining > 0L) {
                        buffer.clear()
                        buffer.limit(minOf(buffer.capacity().toLong(), remaining).toInt())
                        val read = fileChannel.read(buffer)
                        if (read < 0) throw IOException("Unexpected end of SAF document")
                        if (read == 0) continue
                        output.write(buffer.array(), 0, read)
                        remaining -= read
                    }
                    output.flush()
                }
            } catch (_: Exception) {
                // Client disconnects and malformed requests are isolated per connection.
            }
        }
    }

    private data class ByteRange(val first: Long, val last: Long)

    private fun parseRange(header: String?, length: Long): ByteRange? {
        if (header == null) return null
        if (!header.startsWith("bytes=") || header.contains(',')) return null
        val value = header.removePrefix("bytes=").trim()
        val dash = value.indexOf('-')
        if (dash < 0) return null
        return try {
            val left = value.substring(0, dash).trim()
            val right = value.substring(dash + 1).trim()
            val first: Long
            val last: Long
            if (left.isEmpty()) {
                val suffix = right.toLong()
                if (suffix <= 0L) return null
                first = maxOf(0L, length - suffix)
                last = length - 1L
            } else {
                first = left.toLong()
                last = if (right.isEmpty()) length - 1L else minOf(right.toLong(), length - 1L)
            }
            if (first < 0L || first >= length || last < first) null
            else ByteRange(first, last)
        } catch (_: NumberFormatException) {
            null
        }
    }

    private fun readLine(input: BufferedInputStream): String? {
        val bytes = ArrayList<Byte>()
        while (bytes.size < 8192) {
            val value = input.read()
            if (value < 0) return if (bytes.isEmpty()) null else bytes.toByteArray().toString(Charsets.US_ASCII)
            if (value == 10) break
            if (value != 13) bytes.add(value.toByte())
        }
        if (bytes.size >= 8192) throw IOException("HTTP header line too long")
        return bytes.toByteArray().toString(Charsets.US_ASCII)
    }

    private fun respond(socket: Socket, code: Int, reason: String, extraHeaders: String = "") {
        val body = "$code $reason".toByteArray(Charsets.US_ASCII)
        val header = "HTTP/1.1 $code $reason\r\n$extraHeaders" +
            "Content-Length: ${body.size}\r\nConnection: close\r\n\r\n"
        socket.getOutputStream().apply {
            write(header.toByteArray(Charsets.US_ASCII))
            write(body)
            flush()
        }
    }

    @Synchronized
    override fun close() {
        if (!stopped.compareAndSet(false, true)) return
        try { serverSocket?.close() } catch (_: IOException) {}
        try { inputStream?.close() } catch (_: IOException) {}
        try { descriptor?.close() } catch (_: IOException) {}
        serverSocket = null
        descriptor = null
        inputStream = null
        channel = null
        worker = null
    }
}
