package com.dsh.screenshotalbum;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewConfiguration;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** 全屏看图：跟手的左右拖动，松手吸附到上一张/下一张，可停在中间。 */
public class ShotViewer extends Activity {

    private static final ExecutorService POOL = Executors.newFixedThreadPool(2);
    private final Handler ui = new Handler(Looper.getMainLooper());

    private FrameLayout root;
    private ImageView cur, incoming;
    private TextView counter;
    private int index;
    private float downX, downY, dragDx;
    private long downTime;
    private boolean longPressFired;
    private final Runnable longPress = this::onLongPress;
    private boolean dragging, settled;
    private int dir; // -1 上一张, 1 下一张, 0 未定

    private Bitmap curBitmap, incomingBitmap;
    private String incomingName;

    private final Map<String, Bitmap> cache = new LinkedHashMap<String, Bitmap>(4, 0.75f, true) {
        @Override protected boolean removeEldestEntry(Map.Entry<String, Bitmap> eldest) { return size() > 4; }
    };

    static void start(Context ctx, int index) {
        Intent i = new Intent(ctx, ShotViewer.class);
        i.putExtra("index", index);
        ctx.startActivity(i);
        if (ctx instanceof Activity) ((Activity) ctx).overridePendingTransition(0, 0);
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        List<MainActivity.Shot> list = MainActivity.VISIBLE;
        index = Math.max(0, Math.min(getIntent().getIntExtra("index", 0), Math.max(0, list.size() - 1)));

        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        this.root = root;

        incoming = new ImageView(this);
        incoming.setScaleType(ImageView.ScaleType.FIT_CENTER);
        root.addView(incoming, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        cur = new ImageView(this);
        cur.setScaleType(ImageView.ScaleType.FIT_CENTER);
        root.addView(cur, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        counter = new TextView(this);
        counter.setTextColor(Color.WHITE);
        counter.setTextSize(13);
        counter.setPadding(dp(18), dp(18), dp(18), dp(18));
        FrameLayout.LayoutParams clp = new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        clp.gravity = Gravity.TOP | Gravity.START;
        root.addView(counter, clp);

        root.setOnTouchListener(this::onTouch);
        setContentView(root);

        show(index);
        root.setAlpha(0f);
        cur.setScaleX(0.94f);
        cur.setScaleY(0.94f);
        root.animate().alpha(1f).setDuration(180).start();
        cur.animate().scaleX(1f).scaleY(1f).setDuration(200).start();
    }

    @Override
    public void onBackPressed() {
        closeViewer();
    }

    private void closeViewer() {
        if (isFinishing()) return;
        cur.animate().scaleX(0.94f).scaleY(0.94f).setDuration(180).start();
        root.animate().alpha(0f).setDuration(180).withEndAction(() -> {
            finish();
            overridePendingTransition(0, 0);
        }).start();
    }

    private void show(int i) {
        List<MainActivity.Shot> list = MainActivity.VISIBLE;
        if (list.isEmpty() || i < 0 || i >= list.size()) { finish(); return; }
        index = i;
        MainActivity.Shot s = list.get(i);
        counter.setText((i + 1) + " / " + list.size() + "   " + s.dateText);
        Bitmap cached = cache.get(s.name);
        if (cached != null && !cached.isRecycled()) {
            curBitmap = cached;
            cur.setImageBitmap(cached);
        } else {
            cur.setImageBitmap(null);
            curBitmap = null;
            load(s, b -> {
                curBitmap = b;
                cur.setImageBitmap(b);
            });
        }
        preload(i);
    }

    private interface BitmapSink { void accept(Bitmap b); }

    private void load(MainActivity.Shot s, BitmapSink sink) {
        POOL.execute(() -> {
            Bitmap b = decode(s);
            if (b != null) synchronized (cache) { cache.put(s.name, b); }
            ui.post(() -> sink.accept(b));
        });
    }

    private void preload(int i) {
        List<MainActivity.Shot> list = MainActivity.VISIBLE;
        for (int d = -1; d <= 1; d += 2) {
            int k = i + d;
            if (k < 0 || k >= list.size()) continue;
            MainActivity.Shot s = list.get(k);
            if (cache.containsKey(s.name)) continue;
            POOL.execute(() -> {
                Bitmap b = decode(s);
                if (b != null) synchronized (cache) { cache.put(s.name, b); }
            });
        }
    }

    private boolean onTouch(View v, MotionEvent ev) {
        List<MainActivity.Shot> list = MainActivity.VISIBLE;
        int w = Math.max(1, getWindow().getDecorView().getWidth());

        switch (ev.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
                longPressFired = false;
                downTime = ev.getEventTime();
                ui.postDelayed(longPress, 500);
                downX = ev.getX();
                downY = ev.getY();
                dragDx = 0;
                dragging = true;
                settled = false;
                dir = 0;
                cur.animate().cancel();
                incoming.animate().cancel();
                return true;

            case MotionEvent.ACTION_MOVE:
                if (!dragging) return true;
                dragDx = ev.getX() - downX;
                if (Math.abs(dragDx) > dp(8)) ui.removeCallbacks(longPress);
                if (dir == 0 && Math.abs(dragDx) > dp(8) && Math.abs(dragDx) > Math.abs(ev.getY() - downY)) {
                    dir = dragDx < 0 ? 1 : -1;
                    int target = index + dir;
                    if (target < 0 || target >= list.size()) {
                        dir = 0; // 到头了，回弹
                    } else {
                        prepareIncoming(list.get(target), dir, w);
                    }
                }
                if (dir != 0) {
                    cur.setTranslationX(dragDx);
                    incoming.setTranslationX((dir > 0 ? w : -w) + dragDx);
                }
                return true;

            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_CANCEL:
                ui.removeCallbacks(longPress);
                dragging = false;
                boolean tapped = Math.abs(dragDx) < dp(10)
                        && Math.abs(ev.getY() - downY) < dp(10)
                        && ev.getEventTime() - downTime < 450
                        && !longPressFired;
                if (tapped) {
                    closeViewer();
                    return true;
                }
                float threshold = Math.max(w * 0.15f, dp(56));
                if (dir != 0 && Math.abs(dragDx) > threshold && incomingBitmap != null) {
                    snapTo(dir, w);
                } else {
                    snapBack(dir, w);
                }
                return true;
        }
        return true;
    }

    private void onLongPress() {
        if (!dragging || Math.abs(dragDx) > dp(8) || longPressFired) return;
        longPressFired = true;
        List<MainActivity.Shot> list = MainActivity.VISIBLE;
        if (index < 0 || index >= list.size()) return;
        final MainActivity.Shot s = list.get(index);
        new AlertDialog.Builder(this)
                .setItems(new String[]{"编辑", "删除"}, (d, which) -> {
                    if (which == 0) {
                        if (!ShotProvider.openEditor(this, new File(s.dir, s.name))) {
                            Toast.makeText(this, "没有可用的图片编辑器", Toast.LENGTH_SHORT).show();
                        }
                    } else {
                        doDelete(s);
                    }
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void doDelete(MainActivity.Shot s) {
        List<MainActivity.Shot> list = MainActivity.VISIBLE;
        File trash = MainActivity.TRASH;
        if (!trash.exists()) trash.mkdirs();
        File src = new File(s.dir, s.name);
        File dst = new File(trash, Long.toString(System.currentTimeMillis(), 36) + "-" + s.name);
        if (!src.renameTo(dst)) {
            Toast.makeText(this, "删除失败", Toast.LENGTH_SHORT).show();
            return;
        }
        MainActivity.ALL.remove(s);
        MainActivity.loaded = false;
        int pos = list.indexOf(s);
        if (pos >= 0) list.remove(pos);
        if (list.isEmpty()) { finish(); return; }
        index = Math.min(index, list.size() - 1);
        show(index);
        Toast.makeText(this, "已移入回收站", Toast.LENGTH_SHORT).show();
    }

    private void prepareIncoming(MainActivity.Shot s, int direction, int w) {
        incomingName = s.name;
        Bitmap cached = cache.get(s.name);
        incoming.setTranslationX(direction > 0 ? w : -w);
        if (cached != null && !cached.isRecycled()) {
            incomingBitmap = cached;
            incoming.setImageBitmap(cached);
            return;
        }
        incomingBitmap = null;
        incoming.setImageBitmap(null);
        load(s, b -> {
            if (s.name.equals(incomingName)) {
                incomingBitmap = b;
                incoming.setImageBitmap(b);
            }
        });
    }

    private void snapTo(final int direction, int w) {
        final float end = direction > 0 ? -w : w;
        cur.animate().translationX(end).alpha(1f).setDuration(180).start();
        incoming.animate().translationX(0f).setDuration(180).withEndAction(() -> {
            // 交换：新图成为当前图
            index += direction;
            curBitmap = incomingBitmap;
            cur.setImageBitmap(curBitmap);
            cur.setTranslationX(0);
            incoming.setImageBitmap(null);
            incoming.setTranslationX(direction > 0 ? w : -w);
            incomingBitmap = null;
            incomingName = null;
            List<MainActivity.Shot> list = MainActivity.VISIBLE;
            if (index >= 0 && index < list.size()) {
                counter.setText((index + 1) + " / " + list.size() + "   " + list.get(index).dateText);
                preload(index);
            }
        }).start();
    }

    private void snapBack(int direction, int w) {
        cur.animate().translationX(0f).setDuration(180).start();
        incoming.animate().translationX(direction > 0 ? w : -w).setDuration(180).start();
    }

    private Bitmap decode(MainActivity.Shot s) {
        File f = new File(s.dir, s.name);
        BitmapFactory.Options probe = new BitmapFactory.Options();
        probe.inJustDecodeBounds = true;
        BitmapFactory.decodeFile(f.getAbsolutePath(), probe);
        int screenW = getResources().getDisplayMetrics().widthPixels;
        int sample = 1;
        while (probe.outWidth / (sample * 2) >= screenW) sample *= 2;
        BitmapFactory.Options o = new BitmapFactory.Options();
        o.inSampleSize = sample;
        o.inPreferredConfig = Bitmap.Config.RGB_565;
        return BitmapFactory.decodeFile(f.getAbsolutePath(), o);
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }
}
