package com.dsh.screenshotalbum;

import android.Manifest;
import android.app.Activity;
import android.app.AppOpsManager;
import android.app.usage.UsageEvents;
import android.app.usage.UsageStatsManager;
import android.app.AlertDialog;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Process;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import android.os.Process;
import android.provider.Settings;
import android.util.LruCache;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.BaseAdapter;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.NumberPicker;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;
import java.io.FileOutputStream;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Calendar;
import java.util.Collections;
import java.util.Comparator;
import java.util.Date;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Set;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public class MainActivity extends Activity {

    public static File SRC = new File(Environment.getExternalStorageDirectory(), "DCIM/Screenshots");
    public static final Map<String, String> NAMES = new HashMap<>();
    static {
        NAMES.put("com.tencent.mm", "微信");
        NAMES.put("tv.danmaku.bili", "B站");
        NAMES.put("com.bilibili.star.bili", "B站");
        NAMES.put("com.miHoYo.Yuanshen", "原神");
        NAMES.put("com.tencent.mobileqq", "QQ");
        NAMES.put("com.able.wisdomtree", "智慧树");
        NAMES.put("com.hypergryph.arknights", "明日方舟");
        NAMES.put("com.sina.weibo", "微博");
        NAMES.put("com.microsoft.emmx", "Edge");
        NAMES.put("com.quark.browser", "夸克");
        NAMES.put("com.kugou.android", "酷狗音乐");
        NAMES.put("com.baidu.tieba", "贴吧");
        NAMES.put("com.taobao.taobao", "淘宝");
        NAMES.put("com.ss.android.ugc.aweme", "抖音");
        NAMES.put("com.jingdong.app.mall", "京东");
        NAMES.put("com.xunmeng.pinduoduo", "拼多多");
        NAMES.put("com.eg.android.AlipayGphone", "支付宝");
        NAMES.put("com.xingin.xhs", "小红书");
        NAMES.put("com.deepseek.chat", "DeepSeek");
        NAMES.put("io.github.ccch1mneyyy.dsh_app", "DSH");
        NAMES.put("com.miui.home", "桌面");
        NAMES.put("lockscreen", "锁屏");
        NAMES.put("com.android.mms", "短信");
        NAMES.put("com.miui.gallery", "相册");
    }

    private static final Pattern PKG = Pattern.compile("((?:com|cn|org|io|tv|net|me|app)\\.[A-Za-z0-9_.]+)");
    private static final Pattern DATE = Pattern.compile(
            "(\\d{4})-?(\\d{2})-?(\\d{2})[-_ ]?(\\d{2})[-:]?(\\d{2})[-:]?(\\d{2})");
    private static final Pattern SHOT = Pattern.compile(
            "^Screenshot_(\\d{4})-(\\d{2})-(\\d{2})-(\\d{2})-(\\d{2})-(\\d{2})-(\\d{3})_(.+?)\\.(jpg|jpeg|png)$",
            Pattern.CASE_INSENSITIVE);

    static final List<Shot> ALL = new ArrayList<>();
    static final List<Shot> VISIBLE = new ArrayList<>();
    static final Map<String, Integer> APP_COUNT = new LinkedHashMap<>();
    static final List<String> APPS = new ArrayList<>();
    static volatile boolean loaded = false;

    private String VER = "";
    private static final int MODE_LIST = 0;
    private static final int MODE_GRID = 1;
    private static final int MODE_TRASH = 2;

    private final ExecutorService loader = Executors.newFixedThreadPool(4);
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final LruCache<String, Bitmap> cache = new LruCache<String, Bitmap>(80 * 1024 * 1024) {
        @Override protected int sizeOf(String key, Bitmap value) { return value.getByteCount(); }
    };

    private LinearLayout titleBox;
    private TextView title, subtitle;
    private LinearLayout actionRow;
    private ListView list;
    private LinearLayout empty;
    private int mode = MODE_LIST;
    private String appName = null;
    private int pageStart = 0;
    private String filterFrom = null;
    private String filterTo = null;
    private final List<Integer> history = new ArrayList<>();
    private List<Day> days = new ArrayList<>();
    private Adapter adapter;
    private boolean pageAnimating;
    private final Runnable pageReset = () -> {
        if (!pageAnimating) return;
        pageAnimating = false;
        list.animate().cancel();
        list.setTranslationX(0f);
        list.setAlpha(1f);
    };
    private float swipeDownX, swipeDownY;
    private boolean swipeTriggered;
    private float gx, gy;
    private boolean gestureLocked, gestureDecided;
    private boolean selecting = false;
    private final List<Shot> trash = new ArrayList<>();
    private final Set<String> selected = new HashSet<>();
    static final File TRASH = new File(Environment.getExternalStorageDirectory(), "Download/截图相册/回收站");

    static class GrabListView extends ListView {
        boolean blockScroll = false;

        GrabListView(Context c) { super(c); }

        @Override
        public boolean onInterceptTouchEvent(MotionEvent ev) {
            if (blockScroll) return true;
            return super.onInterceptTouchEvent(ev);
        }

        @Override
        public boolean onTouchEvent(MotionEvent ev) {
            if (blockScroll) return true;
            return super.onTouchEvent(ev);
        }
    }

    static class Shot {
        final String name, app, day, dateText;
        final long ts;
        final File dir;
        Shot(String n, String a, String d, String t, long ts) { this(n, a, d, t, ts, SRC); }
        Shot(String n, String a, String d, String t, long ts, File dir) {
            name = n; app = a; day = d; dateText = t; this.ts = ts; this.dir = dir;
        }
    }

    static class Day {
        final String day;
        final List<Shot> items = new ArrayList<>();
        Day(String d) { day = d; }
    }

    private void installCrashLog() {
        final Thread.UncaughtExceptionHandler prev = Thread.getDefaultUncaughtExceptionHandler();
        Thread.setDefaultUncaughtExceptionHandler((t, e) -> {
            try {
                File f = new File(Environment.getExternalStorageDirectory(), "Download/截图相册-crash.log");
                StringWriter sw = new StringWriter();
                e.printStackTrace(new PrintWriter(sw));
                FileOutputStream fos = new FileOutputStream(f, true);
                fos.write((new SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.ROOT).format(new Date())
                        + "\n" + sw + "\n\n").getBytes());
                fos.close();
            } catch (Throwable ignored) {}
            if (prev != null) prev.uncaughtException(t, e);
        });
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        installCrashLog();
        cleanOldCache();
        try {
            VER = "v" + getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
        } catch (Exception e) {
            VER = "";
        }
        buildUi();
        if (hasPermission()) scan(); else requestPermission();
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (hasPermission() && !loaded) scan();
    }

    @Override
    public void onBackPressed() {
        if (selecting) {
            selecting = false;
            selected.clear();
            if (mode == MODE_TRASH) renderTrash();
            else if (mode == MODE_GRID) showGrid();
            else showList();
            return;
        }
        if (mode == MODE_GRID && filterFrom != null) { clearFilter(); return; }
        if (mode == MODE_GRID || mode == MODE_TRASH) { animatePage(-1, this::showList); return; }
        super.onBackPressed();
    }

    // ── UI 骨架 ───────────────────────────────────────────────────────
    private void buildUi() {
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(0xFFF5F5F7);

        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        root.addView(col, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.VERTICAL);
        bar.setBackgroundColor(Color.WHITE);
        bar.setPadding(dp(14), dp(12), dp(14), dp(8));
        titleBox = new LinearLayout(this);
        titleBox.setOrientation(LinearLayout.HORIZONTAL);
        titleBox.setGravity(Gravity.CENTER_VERTICAL);
        title = new TextView(this);
        title.setTextSize(18);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setTextColor(0xFF111111);
        titleBox.addView(title, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        subtitle = new TextView(this);
        subtitle.setTextSize(12);
        subtitle.setTextColor(0xFF6B7280);
        LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        slp.leftMargin = dp(8);
        titleBox.addView(subtitle, slp);
        bar.addView(titleBox);
        col.addView(bar);

        list = new GrabListView(this);
        list.setDivider(null);
        list.setDividerHeight(0);
        list.setPadding(0, dp(4), 0, 0);
        list.setClipToPadding(false);
        col.addView(list, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));

        actionRow = new LinearLayout(this);
        actionRow.setOrientation(LinearLayout.VERTICAL);
        actionRow.setPadding(dp(10), dp(8), dp(10), dp(12));
        actionRow.setBackgroundColor(Color.WHITE);
        col.addView(actionRow);

        empty = new LinearLayout(this);
        empty.setOrientation(LinearLayout.VERTICAL);
        empty.setGravity(Gravity.CENTER);
        empty.setPadding(dp(30), dp(30), dp(30), dp(30));
        empty.setVisibility(View.GONE);
        root.addView(empty, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        setContentView(root);


        showList();
    }

    private void showEmpty(String text, boolean withButton) {
        empty.removeAllViews();
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setTextSize(14);
        tv.setGravity(Gravity.CENTER);
        tv.setTextColor(0xFF6B7280);
        tv.setLineSpacing(dp(6), 1f);
        empty.addView(tv);
        if (withButton) {
            TextView b = new TextView(this);
            b.setText("去授权");
            b.setTextSize(15);
            b.setTextColor(Color.WHITE);
            b.setGravity(Gravity.CENTER);
            GradientDrawable bg = new GradientDrawable();
            bg.setColor(0xFFF59E0B);
            bg.setCornerRadius(dp(24));
            b.setBackground(bg);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(150), dp(44));
            lp.topMargin = dp(16);
            b.setLayoutParams(lp);
            b.setOnClickListener(v -> requestPermission());
            empty.addView(b);
        }
        empty.setVisibility(View.VISIBLE);
        list.setVisibility(View.GONE);
        if (actionRow != null) {
            empty.post(() -> {
                ViewGroup.LayoutParams raw = empty.getLayoutParams();
                if (raw instanceof FrameLayout.LayoutParams) {
                    FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) raw;
                    lp.bottomMargin = actionRow.getVisibility() == View.VISIBLE ? actionRow.getHeight() : 0;
                    empty.setLayoutParams(lp);
                }
            });
        }
    }

    private void hideEmpty() {
        empty.setVisibility(View.GONE);
        list.setVisibility(View.VISIBLE);
    }

    private String appLabel(String pkg) {
        String mapped = NAMES.get(pkg);
        if (mapped != null) return mapped;
        try {
            PackageManager pm = getPackageManager();
            ApplicationInfo ai = pm.getApplicationInfo(pkg, 0);
            String label = pm.getApplicationLabel(ai).toString();
            if (label != null && !label.isEmpty()) return label;
        } catch (Exception ignored) {}
        return pkg.contains(".") ? pkg.substring(pkg.lastIndexOf('.') + 1) : pkg;
    }

    private void cleanOldCache() {
        // 老版本（WebView 版）把缩略图写在这里，新版只用内存，开机顺手清掉
        new Thread(() -> {
            File dir = new File(getCacheDir(), "thumbs");
            File[] fs = dir.listFiles();
            if (fs != null) for (File f : fs) f.delete();
            dir.delete();
        }).start();
    }

    private boolean hasPermission() {
        if (Build.VERSION.SDK_INT >= 30) return Environment.isExternalStorageManager();
        return checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED;
    }

    private void requestPermission() {
        if (Build.VERSION.SDK_INT >= 30) {
            showEmpty("需要「所有文件访问」权限才能读取截图目录。\n请在设置里打开，然后返回。", true);
            try {
                startActivity(new Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                        Uri.parse("package:" + getPackageName())));
            } catch (Exception e) {
                startActivity(new Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION));
            }
        } else {
            requestPermissions(new String[]{Manifest.permission.READ_EXTERNAL_STORAGE}, 1);
        }
    }

    // ── 扫描 ──────────────────────────────────────────────────────────
    private boolean hasImages(File d) {
        File[] fs = d == null ? null : d.listFiles();
        if (fs == null) return false;
        for (File f : fs) {
            if (!f.isFile()) continue;
            String n = f.getName().toLowerCase(Locale.ROOT);
            if ((n.endsWith(".jpg") || n.endsWith(".png") || n.endsWith(".jpeg") || n.endsWith(".webp"))
                    && n.startsWith("screenshot")) return true;
        }
        return false;
    }

    private File pickSourceDir() {
        if (hasImages(SRC)) return SRC;
        File ext = Environment.getExternalStorageDirectory();
        String[] known = {
                "DCIM/Screenshots", "DCIM/ScreenShots", "DCIM/screenshots", "DCIM/截屏", "DCIM/截图",
                "Pictures/Screenshots", "Pictures/ScreenShots", "Pictures/截屏", "Pictures/截图",
                "Screenshots", "截图"
        };
        for (String k : known) {
            File d = new File(ext, k);
            if (hasImages(d)) return d;
        }
        for (String parent : new String[]{"DCIM", "Pictures"}) {
            File[] subs = new File(ext, parent).listFiles();
            if (subs == null) continue;
            for (File d : subs) {
                if (!d.isDirectory()) continue;
                String low = d.getName().toLowerCase(Locale.ROOT);
                if ((low.contains("screen") || d.getName().contains("截")) && hasImages(d)) return d;
            }
        }
        return SRC;
    }

    private void scan() {
        if (!hasPermission()) { requestPermission(); return; }
        SRC = pickSourceDir();
        final int prevMode = mode;
        final String prevApp = appName;
        final int prevStart = pageStart;
        subtitle.setText("扫描中…");
        loader.execute(() -> {
            List<Shot> found = new ArrayList<>();
            File[] files = SRC.listFiles();
            if (files != null) {
                for (File f : files) {
                    if (!f.isFile()) continue;
                    String n = f.getName();
                    String lower = n.toLowerCase(Locale.ROOT);
                    if (!(lower.endsWith(".jpg") || lower.endsWith(".jpeg") || lower.endsWith(".png"))) continue;
                    long ts = f.lastModified();
                    String base = n.substring(0, n.lastIndexOf('.'));
                    String pkg = null;
                    Matcher pm = PKG.matcher(base);
                    if (pm.find()) {
                        pkg = pm.group(1).replaceAll("[-_]+$", "");
                        pkg = pkg.replaceAll("(?i)[-_]?\\d{9,}edit$", "");
                    }
                    String day = null;
                    Matcher dm = DATE.matcher(base);
                    if (dm.find()) {
                        day = dm.group(1) + "-" + dm.group(2) + "-" + dm.group(3);
                        try {
                            ts = new SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.ROOT)
                                    .parse(day + "T" + dm.group(4) + ":" + dm.group(5) + ":" + dm.group(6)).getTime();
                        } catch (Exception ignored) {}
                    } else {
                        day = new SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).format(new Date(ts));
                    }
                    String app = pkg == null ? "其他图片" : appLabel(pkg);
                    found.add(new Shot(n, app, day, day, ts));
                }
            }
            Collections.sort(found, (a, b) -> Long.compare(b.ts, a.ts));
            Map<String, Integer> counts = new HashMap<>();
            for (Shot s : found) counts.merge(s.app, 1, Integer::sum);
            List<String> order = new ArrayList<>(counts.keySet());
            Collections.sort(order, (a, b) -> counts.get(b) - counts.get(a));
            ui.post(() -> {
                ALL.clear(); ALL.addAll(found);
                APP_COUNT.clear();
                for (String a : order) APP_COUNT.put(a, counts.get(a));
                APPS.clear(); APPS.addAll(order);
                loaded = true;
                selecting = false;
                selected.clear();
                if (prevMode == MODE_TRASH) {
                    openTrash();
                } else if (prevMode == MODE_GRID && (prevApp == null || APPS.contains(prevApp))) {
                    appName = prevApp;
                    buildDays();
                    pageStart = Math.min(prevStart, Math.max(0, days.size() - 1));
                    showGrid(true);
                } else {
                    showList();
                }
            });
        });
    }

    // ── 来源列表 ──────────────────────────────────────────────────────
    private void showList() {
        mode = MODE_LIST;
        appName = null;
        pageStart = 0;
        history.clear();
        days.clear();
        title.setText("截图相册");
        subtitle.setText(ALL.size() + " 张 · " + APPS.size() + " 个来源 · " + VER);
        actionRow.removeAllViews();
        actionRow.setVisibility(View.GONE);
        if (!loaded) { showEmpty("正在读取…", false); if (!hasPermission()) requestPermission(); return; }
        if (ALL.isEmpty()) {
            empty.removeAllViews();
            TextView tv = new TextView(this);
            tv.setText("没有找到截图。\n\n已检查 DCIM/Screenshots、Pictures/Screenshots 等常见目录。\n如果你的截图在别的文件夹，可以把它挪进 DCIM/Screenshots，或者告诉我路径。");
            tv.setTextSize(14);
            tv.setTextColor(0xFF6B7280);
            tv.setGravity(Gravity.CENTER);
            tv.setLineSpacing(dp(6), 1f);
            empty.addView(tv);
            TextView again = new TextView(this);
            again.setText("重新扫描");
            again.setTextSize(15);
            again.setTextColor(Color.WHITE);
            again.setGravity(Gravity.CENTER);
            GradientDrawable bg = new GradientDrawable();
            bg.setColor(0xFF3B82F6);
            bg.setCornerRadius(dp(24));
            again.setBackground(bg);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(150), dp(44));
            lp.topMargin = dp(16);
            again.setLayoutParams(lp);
            again.setOnClickListener(v -> scan());
            empty.addView(again);
            empty.setVisibility(View.VISIBLE);
            list.setVisibility(View.GONE);
            return;
        }
        hideEmpty();
        List<Row> rows = new ArrayList<>();
        rows.add(Row.source("全部来源", ALL.size(), null));
        rows.add(Row.trash(trashCount()));
        for (String a : APPS) rows.add(Row.source(a, APP_COUNT.get(a), a));
        adapter = new Adapter(rows);
        list.setAdapter(adapter);
        list.setSelection(0);
    }

    private void openApp(String app) {
        animatePage(1, () -> {
            appName = app;
            pageStart = 0;
            history.clear();
            buildDays();
            showGrid(true);
        });
    }

    private void buildDays() {
        days = new ArrayList<>();
        Day cur = null;
        for (Shot s : ALL) {
            if (appName != null && !s.app.equals(appName)) continue;
            if (filterFrom != null && s.day.compareTo(filterFrom) < 0) continue;
            if (filterTo != null && s.day.compareTo(filterTo) > 0) continue;
            if (cur == null || !cur.day.equals(s.day)) {
                cur = new Day(s.day);
                days.add(cur);
            }
            cur.items.add(s);
        }
    }

    // ── 网格页 ────────────────────────────────────────────────────────
    private void showGrid() {
        showGrid(false);
    }

    @Override
    public boolean dispatchTouchEvent(MotionEvent ev) {
        if (pageAnimating) return super.dispatchTouchEvent(ev);
        if (mode == MODE_GRID && !selecting) {
            switch (ev.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    gx = ev.getX();
                    gy = ev.getY();
                    gestureDecided = false;
                    gestureLocked = false;
                    swipeTriggered = false;
                    break;
                case MotionEvent.ACTION_MOVE: {
                    float dx = ev.getX() - gx;
                    float dy = ev.getY() - gy;
                    if (!gestureDecided && Math.max(Math.abs(dx), Math.abs(dy)) > dp(10)) {
                        gestureDecided = true;
                        gestureLocked = Math.abs(dx) > Math.abs(dy);
                        if (gestureLocked) {
                            MotionEvent cancel = MotionEvent.obtain(ev);
                            cancel.setAction(MotionEvent.ACTION_CANCEL);
                            super.dispatchTouchEvent(cancel);
                            cancel.recycle();
                        }
                    }
                    if (gestureLocked) {
                        swipeTriggered = true;
                        return true;
                    }
                    break;
                }
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL: {
                    if (gestureLocked) {
                        float dx = ev.getX() - gx;
                        float dy = ev.getY() - gy;
                        gestureLocked = false;
                        gestureDecided = false;
                        if (Math.abs(dx) > dp(48) && Math.abs(dx) > Math.abs(dy)) {
                            swipeTriggered = true;
                            if (dx < 0) gotoNextPage();
                            else gotoPrevPage();
                        }
                        return true;
                    }
                    gestureDecided = false;
                    break;
                }
            }
        }
        return super.dispatchTouchEvent(ev);
    }

    private void gotoNextPage() {
        int end = pageEnd();
        if (end >= days.size()) return;
        history.add(pageStart);
        pageStart = end;
        animatePage(1, () -> showGrid(true));
    }

    private void gotoPrevPage() {
        if (pageStart == 0) return;
        pageStart = history.isEmpty() ? Math.max(0, pageStart - 8) : history.remove(history.size() - 1);
        animatePage(-1, () -> showGrid(true));
    }

    private void animatePage(final int dir, final Runnable commit) {
        list.animate().cancel();
        ui.removeCallbacks(pageReset);
        pageAnimating = true;
        ui.postDelayed(pageReset, 900);
        final float w = Math.max(1, list.getWidth());
        list.animate().translationX(-dir * w * 0.35f).alpha(0f).setDuration(110).withEndAction(() -> {
            list.setTranslationX(0f);
            commit.run();
            list.setAlpha(0f);
            list.animate().alpha(1f).setDuration(160).withEndAction(() -> {
                pageAnimating = false;
                ui.removeCallbacks(pageReset);
                list.setTranslationX(0f);
                list.setAlpha(1f);
            }).start();
        }).start();
    }

    private void showGrid(boolean resetScroll) {
        if (!pageAnimating) {
            list.setTranslationX(0f);
            list.setAlpha(1f);
        }
        int keepFirst = list.getFirstVisiblePosition();
        View keepView = list.getChildAt(0);
        int keepTop = keepView == null ? 0 : keepView.getTop();
        mode = MODE_GRID;
        if (!days.isEmpty() && pageStart >= days.size()) pageStart = days.size() - 1;
        if (pageStart < 0) pageStart = 0;
        String name = appName == null ? "全部来源" : appName;
        title.setText(name);
        int used = pageEnd() - pageStart;
        if (selecting) {
            subtitle.setText("已选 " + selected.size() + " 张");
        } else {
            List<Integer> starts = pageStarts();
            int pageNo = starts.indexOf(pageStart) + 1;
            if (pageNo <= 0) pageNo = 1;
            String from = days.isEmpty() ? "" : days.get(pageStart).day;
            String to = days.isEmpty() ? "" : days.get(Math.min(pageStart + used - 1, days.size() - 1)).day;
            String range = from.equals(to) ? from : from + " 至 " + to;
            int founded = 0;
            for (Day d : days) founded += d.items.size();
            String prefix = filterFrom != null ? "已筛选 · " : "";
            subtitle.setText(prefix + founded + " 张 · " + range + " · 第 " + pageNo + "/" + starts.size() + " 页");
        }
        buildActions();
        if (days.isEmpty()) {
            subtitle.setText(VER);
            String who = appName == null ? "" : "「" + appName + "」";
            showEmpty(who + "在当前时间范围内没有图片。\n可以换个日期，或点「清除筛选」回到全部。", false);
            return;
        }
        hideEmpty();
        renderPage(keepFirst, keepTop, resetScroll);
    }

    private List<Integer> pageStarts() {
        List<Integer> starts = new ArrayList<>();
        int i = 0;
        while (i < days.size()) {
            starts.add(i);
            int used = 0, count = 0;
            while (i + used < days.size() && used < 8) {
                int n = days.get(i + used).items.size();
                if (used > 0 && count + n > 96) break;
                count += n;
                used++;
            }
            i += Math.max(1, used);
        }
        if (starts.isEmpty()) starts.add(0);
        return starts;
    }

    private int pageEnd() {
        int used = 0, count = 0;
        while (pageStart + used < days.size() && used < 8) {
            int n = days.get(pageStart + used).items.size();
            if (used > 0 && count + n > 96) break;
            count += n;
            used++;
        }
        return pageStart + Math.max(1, used);
    }

    private void renderPage(int keepFirst, int keepTop, boolean resetScroll) {
        int end = pageEnd();
        VISIBLE.clear();
        List<Row> rows = new ArrayList<>();
        for (int d = pageStart; d < end && d < days.size(); d++) {
            Day day = days.get(d);
            rows.add(Row.header(dayLabel(day.day), day.items.size()));
            for (int i = 0; i < day.items.size(); i += 3) {
                rows.add(Row.images(day.items.subList(i, Math.min(i + 3, day.items.size()))));
                VISIBLE.addAll(day.items.subList(i, Math.min(i + 3, day.items.size())));
            }
        }
        adapter = new Adapter(rows);
        list.setAdapter(adapter);
        if (resetScroll) list.setSelection(0);
        else list.setSelectionFromTop(keepFirst, keepTop);
    }

    private void buildActions() {
        actionRow.removeAllViews();
        actionRow.setVisibility(View.VISIBLE);
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        actionRow.addView(row, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        if (selecting) {
            addActionTo(row, "全选本页", v -> {
                for (Shot s : VISIBLE) selected.add(s.name);
                refreshSelectionUi();
            });
            addActionTo(row, "删除（" + selected.size() + "）", 0xFFDC2626, v -> confirmDelete());
            addActionTo(row, "取消选择", v -> {
                selecting = false;
                selected.clear();
                showGrid();
            });
            return;
        }
        addActionTo(row, "选择", v -> {
            selecting = true;
            selected.clear();
            showGrid();
        });
        addActionTo(row, "刷新", v -> scan());
        addActionTo(row, "跳页/时间", v -> askJump());
        if (filterFrom != null) {
            addActionTo(row, "清除筛选", v -> clearFilter());
        }
    }

    private void askJump() {
        new AlertDialog.Builder(this)
                .setTitle("跳转 / 筛选")
                .setItems(new String[]{"按页码跳转", "按时间范围筛选"}, (d, which) -> {
                    if (which == 0) askPage();
                    else askFilter();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void askPage() {
        final List<Integer> starts = pageStarts();
        final int total = starts.size();
        final android.widget.EditText input = new android.widget.EditText(this);
        input.setHint("1 - " + total);
        input.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        new AlertDialog.Builder(this)
                .setTitle("跳到第几页（共 " + total + " 页）")
                .setView(input)
                .setNegativeButton("取消", null)
                .setPositiveButton("跳转", (d, w) -> {
                    int target;
                    try {
                        target = Integer.parseInt(input.getText().toString().trim());
                    } catch (Exception e) {
                        Toast.makeText(this, "请输入数字", Toast.LENGTH_SHORT).show();
                        return;
                    }
                    if (target < 1 || target > total) {
                        Toast.makeText(this, "页码超出范围", Toast.LENGTH_SHORT).show();
                        return;
                    }
                    int dir = target - 1 > pageStart ? 1 : -1;
                    history.clear();
                    pageStart = starts.get(target - 1);
                    animatePage(dir, () -> showGrid(true));
                })
                .show();
    }

    private interface DateSink {
        void accept(String ymd);
    }

    private int daysInMonth(int y, int m) {
        Calendar c = Calendar.getInstance();
        c.set(y, m - 1, 1);
        return c.getActualMaximum(Calendar.DAY_OF_MONTH);
    }

    private void pickDate(String title, String initial, DateSink sink) {
        Calendar now = Calendar.getInstance();
        int y0 = now.get(Calendar.YEAR);
        int m0 = now.get(Calendar.MONTH) + 1;
        int d0 = now.get(Calendar.DAY_OF_MONTH);
        if (initial != null && initial.length() == 10) {
            try {
                y0 = Integer.parseInt(initial.substring(0, 4));
                m0 = Integer.parseInt(initial.substring(5, 7));
                d0 = Integer.parseInt(initial.substring(8, 10));
            } catch (Exception ignored) {}
        }
        final NumberPicker year = new NumberPicker(this);
        final NumberPicker month = new NumberPicker(this);
        final NumberPicker day = new NumberPicker(this);
        year.setMinValue(2000);
        year.setMaxValue(now.get(Calendar.YEAR));
        year.setValue(Math.max(2000, Math.min(y0, now.get(Calendar.YEAR))));
        year.setWrapSelectorWheel(false);
        month.setMinValue(1);
        month.setMaxValue(12);
        month.setValue(Math.max(1, Math.min(m0, 12)));
        day.setMinValue(1);
        day.setMaxValue(daysInMonth(year.getValue(), month.getValue()));
        day.setValue(Math.max(1, Math.min(d0, day.getMaxValue())));

        NumberPicker.OnValueChangeListener clamp = (picker, oldV, newV) -> {
            int max = daysInMonth(year.getValue(), month.getValue());
            day.setMaxValue(max);
            if (day.getValue() > max) day.setValue(max);
        };
        year.setOnValueChangedListener(clamp);
        month.setOnValueChangedListener(clamp);

        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setPadding(dp(24), dp(8), dp(24), 0);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        year.setLayoutParams(lp);
        month.setLayoutParams(new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        day.setLayoutParams(new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        row.addView(year);
        row.addView(month);
        row.addView(day);

        new AlertDialog.Builder(this)
                .setTitle(title)
                .setView(row)
                .setNegativeButton("取消", null)
                .setPositiveButton("确定", (d, w) -> sink.accept(String.format(Locale.ROOT, "%04d-%02d-%02d",
                        year.getValue(), month.getValue(), day.getValue())))
                .show();
    }

    private void askFilter() {
        pickDate("选择起始日期", filterFrom, from -> pickDate("选择结束日期", filterTo != null ? filterTo : from, to -> {
            if (from.compareTo(to) > 0) {
                Toast.makeText(this, "起始日期不能晚于结束日期", Toast.LENGTH_SHORT).show();
                return;
            }
            filterFrom = from;
            filterTo = to;
            buildDays();
            pageStart = 0;
            history.clear();
            showGrid(true);
        }));
    }

    private void addActionTo(LinearLayout row, String label, View.OnClickListener click) {
        addAction(row, label, 0xFF374151, click);
    }

    private void addActionTo(LinearLayout row, String label, int color, View.OnClickListener click) {
        addAction(row, label, color, click);
    }

    private void addAction(String label, View.OnClickListener click) {
        addAction(actionRow, label, 0xFF374151, click);
    }

    private void addAction(LinearLayout row, String label, View.OnClickListener click) {
        addAction(row, label, 0xFF374151, click);
    }

    private void addAction(LinearLayout row, String label, int color, View.OnClickListener click) {
        TextView b = new TextView(this);
        b.setText(label);
        b.setTextSize(13);
        b.setGravity(Gravity.CENTER);
        b.setTextColor(color);
        b.setPadding(0, dp(8), 0, dp(8));
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(0xFFF0F1F4);
        bg.setCornerRadius(dp(10));
        b.setBackground(bg);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        lp.rightMargin = dp(8);
        b.setOnClickListener(click);
        b.setLayoutParams(lp);
        row.addView(b);
    }

    // ── 行模型与适配器 ────────────────────────────────────────────────
    static class Row {
        final int type;
        final String text;
        final int count;
        final String app;
        final List<Shot> items;
        private Row(int t, String s, int c, String a, List<Shot> i) { type = t; text = s; count = c; app = a; items = i; }
        static Row source(String name, int c, String a) { return new Row(0, name, c, a, null); }
        static Row trash(int c) { return new Row(0, "回收站", c, null, null); }
        static Row header(String day, int c) { return new Row(1, day, c, null, null); }
        static Row images(List<Shot> i) { return new Row(2, null, 0, null, i); }
    }

    class Adapter extends BaseAdapter {
        private final List<Row> rows;
        Adapter(List<Row> rows) { this.rows = rows; }
        @Override public int getCount() { return rows.size(); }
        @Override public Object getItem(int i) { return rows.get(i); }
        @Override public long getItemId(int i) { return i; }
        @Override public int getViewTypeCount() { return 3; }
        @Override public int getItemViewType(int i) { return rows.get(i).type; }
        @Override public boolean isEnabled(int i) { return rows.get(i).type != 1; }

        @Override
        public View getView(int index, View convert, ViewGroup parent) {
            Row row = rows.get(index);
            int width = getResources().getDisplayMetrics().widthPixels - dp(12);

            if (row.type == 0) {
                LinearLayout wrap = new LinearLayout(MainActivity.this);
                wrap.setOrientation(LinearLayout.HORIZONTAL);
                wrap.setGravity(Gravity.CENTER_VERTICAL);
                wrap.setPadding(dp(16), dp(15), dp(16), dp(15));
                wrap.setBackgroundColor(Color.WHITE);
                TextView name = new TextView(MainActivity.this);
                name.setText(row.text);
                name.setTextSize(15);
                name.setTextColor(0xFF111111);
                wrap.addView(name, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
                TextView count = new TextView(MainActivity.this);
                if (row.count < 0) count.setVisibility(View.GONE);
                else count.setText(row.count + " 张");
                count.setTextSize(13);
                count.setTextColor(0xFF9CA3AF);
                wrap.addView(count);
                TextView chev = new TextView(MainActivity.this);
                chev.setText("›");
                chev.setTextSize(16);
                chev.setTextColor(0xFFB0B4BB);
                chev.setPadding(dp(8), 0, 0, 0);
                wrap.addView(chev);
                if ("回收站".equals(row.text)) {
                    wrap.setOnClickListener(v -> openTrash());
                } else {
                    wrap.setOnClickListener(v -> openApp(row.app));
                }
                View divider = new View(MainActivity.this);
                divider.setBackgroundColor(0xFFEDEEF1);
                LinearLayout outer = new LinearLayout(MainActivity.this);
                outer.setOrientation(LinearLayout.VERTICAL);
                outer.addView(wrap);
                linearDivider(outer, divider);
                return outer;
            }

            if (row.type == 1) {
                TextView d = new TextView(MainActivity.this);
                d.setText(row.text + " · " + row.count + " 张");
                d.setTextSize(12.5f);
                d.setTypeface(Typeface.DEFAULT_BOLD);
                d.setTextColor(0xFF6B7280);
                d.setPadding(dp(14), dp(14), dp(14), dp(6));
                return d;
            }

            LinearLayout line = new LinearLayout(MainActivity.this);
            line.setOrientation(LinearLayout.HORIZONTAL);
            line.setPadding(dp(4), 0, dp(4), dp(2));
            int cellW = width / 3;
            int cellH = cellW * 2;
            for (int k = 0; k < row.items.size(); k++) {
                FrameLayout cell = new FrameLayout(MainActivity.this);
                LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(cellW, cellH);
                lp.rightMargin = dp(2);
                cell.setLayoutParams(lp);
                ImageView iv = new ImageView(MainActivity.this);
                iv.setScaleType(ImageView.ScaleType.CENTER_CROP);
                iv.setBackgroundColor(0xFFE5E7EB);
                cell.addView(iv, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
                line.addView(cell);
                {
                    Shot s = row.items.get(k);
                    iv.setTag(s.name);
                    if (selecting) {
                        TextView check = new TextView(MainActivity.this);
                        boolean on = selected.contains(s.name);
                        GradientDrawable dot = new GradientDrawable();
                        dot.setShape(GradientDrawable.OVAL);
                        if (on) {
                            dot.setColor(0xFF3B82F6);
                            check.setText("✓");
                        } else {
                            dot.setColor(0x33FFFFFF);
                            dot.setStroke(dp(2), Color.WHITE);
                            check.setText("");
                        }
                        check.setBackground(dot);
                        check.setTextColor(Color.WHITE);
                        check.setTextSize(13);
                        check.setGravity(Gravity.CENTER);
                        FrameLayout.LayoutParams clp = new FrameLayout.LayoutParams(dp(22), dp(22));
                        clp.gravity = Gravity.TOP | Gravity.END;
                        clp.topMargin = dp(6);
                        clp.rightMargin = dp(6);
                        cell.addView(check, clp);
                        if (on) iv.setAlpha(0.55f); else iv.setAlpha(1f);
                        final Shot target = s;
                        iv.setOnClickListener(v -> {
                            if (swipeTriggered) { swipeTriggered = false; return; }
                            if (selected.contains(target.name)) selected.remove(target.name);
                            else selected.add(target.name);
                            refreshSelectionUi();
                        });
                    } else {
                        iv.setAlpha(1f);
                        iv.setOnClickListener(v -> {
                            if (swipeTriggered) { swipeTriggered = false; return; }
                            openViewer(s);
                        });
                    }
                    iv.setOnLongClickListener(v -> {
                        if (selecting) return true;
                        iv.animate().cancel();
                        iv.animate().scaleX(0.94f).scaleY(0.94f).setDuration(100).withEndAction(() -> {
                            selecting = true;
                            selected.clear();
                            selected.add(s.name);
                            if (mode == MODE_TRASH) renderTrash();
                            else refreshSelectionUi();
                            iv.animate().scaleX(1f).scaleY(1f).setDuration(300).start();
                        }).start();
                        return true;
                    });
                    loadThumb(s, iv);
                }
            }
            return line;
        }
    }

    private void linearDivider(LinearLayout parent, View divider) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
        lp.leftMargin = dp(16);
        parent.addView(divider, lp);
    }

    private void loadThumb(Shot s, ImageView iv) {
        Bitmap cached = cache.get(s.name);
        if (cached != null) { iv.setImageBitmap(cached); return; }
        iv.setImageDrawable(null);
        loader.execute(() -> {
            File f = new File(s.dir, s.name);
            BitmapFactory.Options probe = new BitmapFactory.Options();
            probe.inJustDecodeBounds = true;
            BitmapFactory.decodeFile(f.getAbsolutePath(), probe);
            if (probe.outWidth <= 0) return;
            int sample = 1;
            while (probe.outWidth / (sample * 2) >= 360) sample *= 2;
            BitmapFactory.Options o = new BitmapFactory.Options();
            o.inSampleSize = sample;
            o.inPreferredConfig = Bitmap.Config.RGB_565;
            Bitmap bmp = BitmapFactory.decodeFile(f.getAbsolutePath(), o);
            if (bmp == null) return;
            cache.put(s.name, bmp);
            ui.post(() -> {
                if (s.name.equals(iv.getTag())) iv.setImageBitmap(bmp);
            });
        });
    }

    private String dayLabel(String day) {
        String[] p = day.split("-");
        int y = Integer.parseInt(p[0]), m = Integer.parseInt(p[1]), d = Integer.parseInt(p[2]);
        Calendar c = Calendar.getInstance();
        c.set(y, m - 1, d);
        String[] wd = {"日", "一", "二", "三", "四", "五", "六"};
        return m + "月" + d + "日 周" + wd[c.get(Calendar.DAY_OF_WEEK) - 1];
    }

    private int trashCount() {
        File[] fs = TRASH.listFiles();
        if (fs == null) return 0;
        int n = 0;
        for (File f : fs) if (f.isFile() && !f.getName().startsWith(".")) n++;
        return n;
    }

    private void openTrash() {
        animatePage(1, () -> {
            mode = MODE_TRASH;
            appName = null;
            selecting = false;
            selected.clear();
            title.setText("回收站");
            buildTrashActions();
            renderTrash();
        });
    }

    private void loadTrash() {
        trash.clear();
        File[] fs = TRASH.listFiles();
        if (fs != null) {
            for (File f : fs) {
                if (!f.isFile() || f.getName().startsWith(".")) continue;
                String n = f.getName();
                int dash = n.indexOf('-');
                String original = dash > 0 ? n.substring(dash + 1) : n;
                String day = new SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).format(new Date(f.lastModified()));
                trash.add(new Shot(n, "回收站", day, original, f.lastModified(), TRASH));
            }
        }
        Collections.sort(trash, (a, b) -> Long.compare(b.ts, a.ts));
    }

    private void renderTrash() {
        int keepFirst = list.getFirstVisiblePosition();
        View keepView = list.getChildAt(0);
        int keepTop = keepView == null ? 0 : keepView.getTop();
        loadTrash();
        VISIBLE.clear();
        VISIBLE.addAll(trash);
        if (trash.isEmpty()) {
            title.setText("回收站");
            subtitle.setText("空");
            actionRow.removeAllViews();
            addActionTo(actionRowRow(), "返回", v -> showList());
            showEmpty("回收站是空的。\n删除的图片会移到这里，可以恢复或彻底删除。", false);
            return;
        }
        hideEmpty();
        title.setText("回收站");
        subtitle.setText((selecting ? "已选 " + selected.size() + " 张 · " : "") + trash.size() + " 张");
        buildTrashActions();
        List<Row> rows = new ArrayList<>();
        for (int i = 0; i < trash.size(); i += 3) {
            rows.add(Row.images(trash.subList(i, Math.min(i + 3, trash.size()))));
        }
        adapter = new Adapter(rows);
        list.setAdapter(adapter);
        list.setSelectionFromTop(keepFirst, keepTop);
    }

    private LinearLayout actionRowRow() {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        actionRow.addView(row, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        return row;
    }

    private void buildTrashActions() {
        actionRow.removeAllViews();
        actionRow.setVisibility(View.VISIBLE);
        LinearLayout row = actionRowRow();
        if (selecting) {
            addActionTo(row, "全选本页", v -> {
                for (Shot s : VISIBLE) selected.add(s.name);
                refreshSelectionUi();
            });
            addActionTo(row, "恢复（" + selected.size() + "）", 0xFF16A34A, v -> restoreSelected(false));
            addActionTo(row, "彻底删除（" + selected.size() + "）", 0xFFDC2626, v -> confirmPurge());
            addActionTo(row, "取消", v -> {
                selecting = false;
                selected.clear();
                renderTrash();
            });
            return;
        }
        addActionTo(row, "全部恢复", 0xFF16A34A, v -> confirmRestoreAll());
        addActionTo(row, "选择", v -> {
            selecting = true;
            selected.clear();
            renderTrash();
        });
        addActionTo(row, "清空", 0xFFDC2626, v -> confirmPurgeAll());
    }

    private void confirmRestoreAll() {
        final int n = trashCount();
        if (n == 0) { Toast.makeText(this, "回收站是空的", Toast.LENGTH_SHORT).show(); return; }
        new AlertDialog.Builder(this)
                .setTitle("全部恢复")
                .setMessage("把回收站里全部 " + n + " 张移回截图目录？")
                .setNegativeButton("取消", null)
                .setPositiveButton("恢复", (d, w) -> restoreSelected(true))
                .show();
    }

    private void confirmPurgeAll() {
        final int n = trashCount();
        if (n == 0) { Toast.makeText(this, "回收站是空的", Toast.LENGTH_SHORT).show(); return; }
        new AlertDialog.Builder(this)
                .setTitle("清空回收站")
                .setMessage("将永久删除回收站里全部 " + n + " 张，无法恢复。")
                .setNegativeButton("取消", null)
                .setPositiveButton("全部删除", (d, w) -> {
                    loader.execute(() -> {
                        File[] fs = TRASH.listFiles();
                        int done = 0;
                        if (fs != null) for (File f : fs) {
                            if (f.isFile() && !f.getName().startsWith(".") && f.delete()) done++;
                        }
                        final int deleted = done;
                        ui.post(() -> {
                            selected.clear();
                            selecting = false;
                            renderTrash();
                            Toast.makeText(this, "已彻底删除 " + deleted + " 张", Toast.LENGTH_SHORT).show();
                        });
                    });
                })
                .show();
    }

    private void confirmPurge() {
        if (selected.isEmpty()) { Toast.makeText(this, "先选几张", Toast.LENGTH_SHORT).show(); return; }
        new AlertDialog.Builder(this)
                .setTitle("彻底删除")
                .setMessage("将永久删除 " + selected.size() + " 张，无法恢复。")
                .setNegativeButton("取消", null)
                .setPositiveButton("彻底删除", (d, w) -> purgeSelected())
                .show();
    }

    private void purgeSelected() {
        final List<String> names = new ArrayList<>(selected);
        loader.execute(() -> {
            int n = 0;
            for (String name : names) {
                File f = new File(TRASH, name);
                if (f.exists() && f.delete()) n++;
            }
            final int deleted = n;
            ui.post(() -> {
                selected.clear();
                selecting = false;
                renderTrash();
                Toast.makeText(this, "已彻底删除 " + deleted + " 张", Toast.LENGTH_SHORT).show();
            });
        });
    }

    private void restoreSelected(boolean all) {
        final List<String> names = new ArrayList<>();
        if (all) {
            for (Shot s : trash) names.add(s.name);
        } else {
            names.addAll(selected);
        }
        if (names.isEmpty()) { Toast.makeText(this, "回收站是空的", Toast.LENGTH_SHORT).show(); return; }
        loader.execute(() -> {
            int done = 0;
            for (String name : names) {
                File f = new File(TRASH, name);
                if (!f.exists()) continue;
                int dash = name.indexOf('-');
                String original = dash > 0 ? name.substring(dash + 1) : name;
                File target = new File(SRC, original);
                int i = 1;
                while (target.exists()) {
                    int dot = original.lastIndexOf('.');
                    String base = dot > 0 ? original.substring(0, dot) : original;
                    String ext = dot > 0 ? original.substring(dot) : "";
                    target = new File(SRC, base + "_" + i + ext);
                    i++;
                }
                if (f.renameTo(target)) done++;
            }
            final int moved = done;
            ui.post(() -> {
                selected.clear();
                selecting = false;
                Toast.makeText(this, "已恢复 " + moved + " 张", Toast.LENGTH_SHORT).show();
                scan();
            });
        });
    }

    private void restoreAll() {
        loader.execute(() -> {
            File[] fs = TRASH.listFiles();
            int done = 0;
            if (fs != null) {
                for (File f : fs) {
                    String name = f.getName();
                    if (!f.isFile() || name.startsWith(".")) continue;
                    int dash = name.indexOf('-');
                    if (dash <= 0) continue;
                    String original = name.substring(dash + 1);
                    File target = new File(SRC, original);
                    int i = 1;
                    while (target.exists()) {
                        int dot = original.lastIndexOf('.');
                        String base = dot > 0 ? original.substring(0, dot) : original;
                        String ext = dot > 0 ? original.substring(dot) : "";
                        target = new File(SRC, base + "_" + i + ext);
                        i++;
                    }
                    if (f.renameTo(target)) done++;
                }
            }
            final int moved = done;
            ui.post(() -> {
                Toast.makeText(this, "已恢复 " + moved + " 张", Toast.LENGTH_SHORT).show();
                scan();
            });
        });
    }

    private void clearFilter() {
        animatePage(-1, () -> {
            filterFrom = null;
            filterTo = null;
            buildDays();
            pageStart = 0;
            history.clear();
            showGrid(true);
        });
    }

    private void refreshSelectionUi() {
        if (mode == MODE_TRASH) {
            subtitle.setText((selecting ? "已选 " + selected.size() + " 张 · " : "") + trash.size() + " 张");
            buildTrashActions();
        } else {
            subtitle.setText("已选 " + selected.size() + " 张");
            buildActions();
        }
        if (adapter != null) adapter.notifyDataSetChanged();
    }

    private void confirmDelete() {
        if (selected.isEmpty()) { Toast.makeText(this, "先选几张再删", Toast.LENGTH_SHORT).show(); return; }
        new AlertDialog.Builder(this)
                .setTitle("移入回收站")
                .setMessage("将把 " + selected.size() + " 张移到「下载/截图相册/回收站」，可恢复。")
                .setNegativeButton("取消", null)
                .setPositiveButton("确认移入", (d, w) -> doDelete())
                .show();
    }

    private void doDelete() {
        final List<String> names = new ArrayList<>(selected);
        loader.execute(() -> {
            int moved = 0;
            if (!TRASH.exists()) TRASH.mkdirs();
            File nomedia = new File(TRASH, ".nomedia");
            if (!nomedia.exists()) {
                try { nomedia.createNewFile(); } catch (Exception ignored) {}
            }
            String stamp = Long.toString(System.currentTimeMillis(), 36);
            for (String n : names) {
                File src = new File(SRC, n);
                if (!src.exists()) continue;
                File dst = new File(TRASH, stamp + "-" + n);
                if (src.renameTo(dst)) moved++;
            }
            final int m = moved;
            ui.post(() -> {
                if (m > 0) {
                    Set<String> gone = new HashSet<>(names);
                    List<Shot> keep = new ArrayList<>();
                    for (Shot s : ALL) if (!gone.contains(s.name)) keep.add(s);
                    ALL.clear(); ALL.addAll(keep);
                    Map<String, Integer> counts = new HashMap<>();
                    for (Shot s : ALL) counts.merge(s.app, 1, Integer::sum);
                    List<String> order = new ArrayList<>(counts.keySet());
                    Collections.sort(order, (a, b) -> counts.get(b) - counts.get(a));
                    APP_COUNT.clear();
                    for (String a : order) APP_COUNT.put(a, counts.get(a));
                    APPS.clear(); APPS.addAll(order);
                }
                selected.clear();
                selecting = false;
                buildDays();
                if (pageStart >= days.size()) pageStart = Math.max(0, days.size() - 1);
                showGrid();
                Toast.makeText(this, "已移入回收站 " + m + " 张", Toast.LENGTH_SHORT).show();
            });
        });
    }

    private void openViewer(Shot s) {
        int i = VISIBLE.indexOf(s);
        ShotViewer.start(this, Math.max(0, i));
        overridePendingTransition(android.R.anim.fade_in, android.R.anim.fade_out);
    }

    int dp(int v) { return Math.round(v * getResources().getDisplayMetrics().density); }
}
