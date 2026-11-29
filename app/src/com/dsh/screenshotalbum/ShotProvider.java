package com.dsh.screenshotalbum;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;

import java.io.File;
import java.io.FileNotFoundException;

/** 把自己目录下的图片以 content:// 暴露给系统编辑器，避免 file:// 在 Android 7+ 被拦。 */
public class ShotProvider extends ContentProvider {

    static final String AUTHORITY = "com.dsh.screenshotalbum.files";

    static Uri uriFor(File f) {
        return Uri.parse("content://" + AUTHORITY + "/f?path=" + Uri.encode(f.getAbsolutePath()));
    }

    static boolean openEditor(android.content.Context ctx, File f) {
        Uri uri = uriFor(f);
        android.content.Intent edit = new android.content.Intent(android.content.Intent.ACTION_EDIT);
        edit.setDataAndType(uri, "image/*");
        edit.addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION);
        try { ctx.startActivity(edit); return true; } catch (Exception ignored) {}
        android.content.Intent view = new android.content.Intent(android.content.Intent.ACTION_VIEW);
        view.setDataAndType(uri, "image/*");
        view.addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION);
        try { ctx.startActivity(view); return true; } catch (Exception e) { return false; }
    }

    @Override public boolean onCreate() { return true; }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        String path = uri.getQueryParameter("path");
        if (path == null || path.isEmpty()) throw new FileNotFoundException("no path");
        File f = new File(path);
        if (!f.isFile()) throw new FileNotFoundException(path);
        return ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override public String getType(Uri uri) { return "image/*"; }
    @Override public Cursor query(Uri uri, String[] p, String s, String[] a, String o) { return null; }
    @Override public Uri insert(Uri uri, ContentValues v) { return null; }
    @Override public int delete(Uri uri, String s, String[] a) { return 0; }
    @Override public int update(Uri uri, ContentValues v, String s, String[] a) { return 0; }
}
