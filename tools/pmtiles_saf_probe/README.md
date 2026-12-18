# PMTiles SAF Range Probe (prototype)

This directory contains an isolated Android/Kotlin proof-of-concept source file.
It is **not wired into the Flutter app**, is not part of either APK, and has not
been built or device-tested.

## Purpose

Test whether a PMTiles archive selected through Android's Storage Access
Framework (SAF) can be read by MapLibre without copying the nearly-1-GB file
into either app's private storage.

`PmtilesSafRangeServer` opens the persisted SAF document URI with
`ContentResolver.openFileDescriptor(uri, "r")`, then serves byte ranges from
the descriptor over a loopback-only HTTP server. It does not create a second
archive or write archive bytes to disk.

The returned style source URL has this form:

```
pmtiles://http://127.0.0.1:<port>/kazakhstan.pmtiles
```

## Required caller responsibilities

1. Launch `ACTION_OPEN_DOCUMENT` (or `ACTION_OPEN_DOCUMENT_TREE` plus a
   document lookup) and request read access.
2. Persist the URI permission with
   `ContentResolver.takePersistableUriPermission(uri, FLAG_GRANT_READ_URI_PERMISSION)`.
3. Keep the selected URI and permission for later launches.
4. Create the server while the app is in the foreground and pass its returned
   URL to the MapLibre style/source configuration.
5. Call `close()` when the map no longer needs the archive or the app is
   shutting down.

Each APK must obtain its own persisted SAF permission for the same shared file.
Android does not share one app's URI permission with another app.

## Important limitations to test

- The SAF provider must expose a seekable file descriptor. Some cloud providers
  return a pipe or non-seekable stream; this prototype rejects those sources.
- MapLibre PMTiles must issue ordinary HTTP range requests. Verify GET, HEAD,
  open-ended ranges, suffix ranges, 206 responses, and Content-Range against a
  real archive before integration.
- The server is loopback-only and intended for foreground use. It is not an
  internet server and does not need hosting or a cloud account.
- Android may stop the process when the app is backgrounded. This prototype
  does not implement a foreground service or cross-app server lifecycle.
- The request handler serializes file seeks/reads because all requests share
  one file descriptor.
- This is a probe, not production-ready code. Add lifecycle handling, request
  limits, tests, and provider compatibility checks before connecting it to
  BAKE MAPS or BAKE MAPS ADMIN.

## Integration boundary

Do not change `lib/main.dart`, the existing PMTiles import, search, map style,
or GitHub Actions workflow as part of this probe. No APK build is triggered.
