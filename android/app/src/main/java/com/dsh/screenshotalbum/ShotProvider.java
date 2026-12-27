package com.dsh.screenshotalbum;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.Environment;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;

import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.util.Locale;

/** 把自己目录下的图片以 content:// 暴露给系统编辑器，避免 file:// 在 Android 7+ 被拦。 */
public class ShotProvider extends ContentProvider {

    static final String AUTHORITY = "com.dsh.screenshotalbum.files";

    static boolean isSupportedImage(String name) {
        String lower = name.toLowerCase(Locale.ROOT);
        return lower.endsWith(".jpg")
            || lower.endsWith(".jpeg")
            || lower.endsWith(".png")
            || lower.endsWith(".webp");
    }

    static String mimeTypeFor(String name) {
        String lower = name.toLowerCase(Locale.ROOT);
        if (lower.endsWith(".png")) return "image/png";
        if (lower.endsWith(".webp")) return "image/webp";
        if (lower.endsWith(".jpg") || lower.endsWith(".jpeg")) return "image/jpeg";
        return "image/*";
    }

    static Uri uriFor(File f) {
        return Uri.parse("content://" + AUTHORITY + "/f?path=" + Uri.encode(f.getAbsolutePath()));
    }

    static boolean openEditor(Context ctx, File f) {
        if (!f.isFile() || !isSupportedImage(f.getName())) {
            return false;
        }
        Uri uri = uriFor(f);
        String mime = mimeTypeFor(f.getName());
        Intent edit = new Intent(Intent.ACTION_EDIT);
        edit.setDataAndType(uri, mime);
        edit.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        try {
            ctx.startActivity(edit);
            return true;
        } catch (Exception ignored) {}
        Intent view = new Intent(Intent.ACTION_VIEW);
        view.setDataAndType(uri, mime);
        view.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        try {
            ctx.startActivity(view);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private static File resolveValidatedFile(Uri uri) throws FileNotFoundException {
        String path = uri.getQueryParameter("path");
        if (path == null || path.isEmpty()) {
            throw new FileNotFoundException("no path");
        }
        try {
            String root = Environment.getExternalStorageDirectory().getCanonicalPath();
            File target = new File(path).getCanonicalFile();
            String canonical = target.getPath();
            if (!canonical.equals(root) && !canonical.startsWith(root + File.separator)) {
                throw new SecurityException("Path outside external storage");
            }
            if (!target.isFile() || !isSupportedImage(target.getName())) {
                throw new FileNotFoundException(canonical);
            }
            return target;
        } catch (IOException e) {
            throw new FileNotFoundException(path);
        }
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (!"r".equals(mode)) {
            throw new SecurityException("Read-only provider");
        }
        File target = resolveValidatedFile(uri);
        return ParcelFileDescriptor.open(target, ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override
    public String getType(Uri uri) {
        String path = uri.getQueryParameter("path");
        return path == null ? "image/*" : mimeTypeFor(path);
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        File target;
        try {
            target = resolveValidatedFile(uri);
        } catch (Exception e) {
            return null;
        }
        String[] cols = (projection != null && projection.length > 0)
            ? projection
            : new String[] { OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE };
        Object[] values = new Object[cols.length];
        for (int i = 0; i < cols.length; i++) {
            if (OpenableColumns.DISPLAY_NAME.equals(cols[i])) {
                values[i] = target.getName();
            } else if (OpenableColumns.SIZE.equals(cols[i])) {
                values[i] = target.length();
            } else {
                values[i] = null;
            }
        }
        MatrixCursor cursor = new MatrixCursor(cols, 1);
        cursor.addRow(values);
        return cursor;
    }

    @Override public Uri insert(Uri uri, ContentValues v) { return null; }
    @Override public int delete(Uri uri, String s, String[] a) { return 0; }
    @Override public int update(Uri uri, ContentValues v, String s, String[] a) { return 0; }
}
