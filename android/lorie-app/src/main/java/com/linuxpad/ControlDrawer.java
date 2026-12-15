package com.linuxpad;

import android.app.Activity;
import android.app.ActivityManager;
import android.content.Context;
import android.graphics.Color;
import android.graphics.Rect;
import android.graphics.drawable.GradientDrawable;
import android.os.BatteryManager;
import android.os.Handler;
import android.os.Looper;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import androidx.core.view.ViewCompat;

import java.util.Collections;

/**
 * 极简侧边控制助手（左边缘点击或右滑呼出）：
 * 顶部实时内存状态 + 显示性能、触控输入、快捷应用与会话管理。
 */
public class ControlDrawer extends FrameLayout {
    public interface Listener {
        void onResolutionSelected(String resolution);
        void onDpiSelected(int dpi);
        void onRefreshRateCycled();
        void onTouchModeCycle();
        void onExtraKeysToggled(boolean show);
        void onToggleKeyboard();
        void onOpenPreferences();
        void onLaunchTerminal();
        void onLaunchChromium();
        void onLaunchSsh();
        void onLaunchFiles();
        void onDiagnostics();
        void onRestartDesktop();
        void onStopAndExit();

        int getTouchMode();
        int getRefreshTier();
        boolean isExtraKeysShown();
    }

    private final ScrollView panelScroll;
    private final LinearLayout panel;
    private final View scrim;
    private final TextView tvMemStatus;
    private final Button btnResToggle;
    private final Button btnDpiToggle;
    private final Button btnRefreshToggle;
    private final Button btnTouchMode;
    private final Button btnExtraKeys;
    private final Listener listener;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private boolean isOpen = false;
    private float edgeDownX = -1f;

    private final Runnable memRefreshTask = new Runnable() {
        @Override
        public void run() {
            if (!isOpen) return;
            updateMemoryBanner();
            handler.postDelayed(this, 2000);
        }
    };

    public ControlDrawer(Context ctx, Listener listener) {
        super(ctx);
        this.listener = listener;
        setLayoutParams(new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        scrim = new View(ctx);
        scrim.setBackgroundColor(0x66000000);
        scrim.setVisibility(GONE);
        scrim.setOnClickListener(v -> close());
        addView(scrim, new LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        int panelWidth = dp(280);
        panelScroll = new ScrollView(ctx);
        panelScroll.setBackgroundColor(0xEB181C24);
        panelScroll.setVisibility(GONE);
        panelScroll.setVerticalScrollBarEnabled(false);
        addView(panelScroll, new LayoutParams(panelWidth, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.START));

        panel = new LinearLayout(ctx);
        panel.setOrientation(LinearLayout.VERTICAL);
        int pad = dp(14);
        panel.setPadding(pad, dp(22), pad, dp(22));
        panelScroll.addView(panel, new LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        // 顶部状态条：实时显示 Android 可用内存
        tvMemStatus = new TextView(ctx);
        tvMemStatus.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        tvMemStatus.setPadding(dp(10), dp(8), dp(10), dp(8));
        tvMemStatus.setBackgroundColor(0xFF0F1218);
        tvMemStatus.setTextColor(0xFFA3E635);
        panel.addView(tvMemStatus, matchWrap(0, dp(10)));

        // --- 显示与性能 ---
        addSectionTitle(ctx, "显示与性能");
        btnResToggle = addControlButton(ctx, "", v -> {
            String cur = ContainerManager.getResolutionPreset(ctx);
            String next;
            if (ContainerManager.RES_SMOOTH.equals(cur)) {
                next = ContainerManager.RES_HD;
            } else if (ContainerManager.RES_HD.equals(cur)) {
                next = ContainerManager.RES_NATIVE;
            } else {
                next = ContainerManager.RES_SMOOTH;
            }
            ContainerManager.setResolutionPreset(ctx, next);
            // 自动联动字体缩放: 按分辨率宽比缩放 DPI, 保持物理字号不变
            // (如 2136@132DPI 切到 3200 原生时 DPI 变为 ~198)
            try {
                int curW = Integer.parseInt(cur.split("x")[0]);
                int nextW = Integer.parseInt(next.split("x")[0]);
                int curDpi = ContainerManager.getDpiPreset(ctx);
                int nextDpi = (int) Math.round(curDpi * (double) nextW / curW);
                nextDpi = Math.max(96, Math.min(264, nextDpi));
                if (nextDpi != curDpi) {
                    ContainerManager.setDpiPreset(ctx, nextDpi);
                    if (this.listener != null) this.listener.onDpiSelected(nextDpi);
                }
            } catch (Exception ignored) {
            }
            refreshLabels();
            if (this.listener != null) this.listener.onResolutionSelected(next);
        });
        btnDpiToggle = addControlButton(ctx, "", v -> {
            int cur = ContainerManager.getDpiPreset(ctx);
            int[] steps = {108, 132, 156, 198, 234};
            int next = steps[0];
            for (int s : steps) {
                if (cur < s) { next = s; break; }
            }
            ContainerManager.setDpiPreset(ctx, next);
            refreshLabels();
            if (this.listener != null) this.listener.onDpiSelected(next);
        });
        btnRefreshToggle = addControlButton(ctx, "", v -> {
            if (this.listener != null) this.listener.onRefreshRateCycled();
            refreshLabels();
        });
        // --- 触控与输入 ---
        addSectionTitle(ctx, "触控与输入");
        btnTouchMode = addControlButton(ctx, "", v -> {
            if (this.listener != null) this.listener.onTouchModeCycle();
            refreshLabels();
        });
        btnExtraKeys = addControlButton(ctx, "", v -> {
            boolean nextShow = this.listener != null && !this.listener.isExtraKeysShown();
            if (this.listener != null) this.listener.onExtraKeysToggled(nextShow);
            refreshLabels();
        });
        addControlButton(ctx, "唤起 / 隐藏系统软键盘", v -> {
            close();
            if (this.listener != null) this.listener.onToggleKeyboard();
        });
        addControlButton(ctx, "X11 完整偏好设置", v -> {
            close();
            if (this.listener != null) this.listener.onOpenPreferences();
        });

        // --- 快捷应用与会话 ---
        addSectionTitle(ctx, "快捷应用与会话");
        addControlButton(ctx, "打开终端 (Terminal)", v -> {
            close();
            if (this.listener != null) this.listener.onLaunchTerminal();
        });
        addControlButton(ctx, "打开 Chromium 浏览器", v -> {
            close();
            if (this.listener != null) this.listener.onLaunchChromium();
        });
        addControlButton(ctx, "远程控制电脑 (SSH)", v -> {
            close();
            if (this.listener != null) this.listener.onLaunchSsh();
        });
        addControlButton(ctx, "打开文件管理器", v -> {
            close();
            if (this.listener != null) this.listener.onLaunchFiles();
        });
        addControlButton(ctx, "一键诊断 (GPU/日志)", v -> {
            if (this.listener != null) this.listener.onDiagnostics();
        });
        addControlButton(ctx, "重启桌面会话", v -> {
            close();
            if (this.listener != null) this.listener.onRestartDesktop();
        });
        Button btnExit = addControlButton(ctx, "安全关闭容器并退出", v -> {
            close();
            if (this.listener != null) this.listener.onStopAndExit();
        });
        btnExit.setTextColor(0xFFFCA5A5);

        // 左边缘悬浮把手（带 › 提示，并注册 SystemGestureExclusionRects 防止被系统返回手势抢占）
        TextView edgeHandle = new TextView(ctx);
        edgeHandle.setText("›");
        edgeHandle.setTextColor(0xCCFFFFFF);
        edgeHandle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18);
        edgeHandle.setGravity(Gravity.CENTER);
        GradientDrawable pillBg = new GradientDrawable();
        pillBg.setColor(0x881A1E26);
        pillBg.setCornerRadii(new float[]{0, 0, dp(12), dp(12), dp(12), dp(12), 0, 0});
        pillBg.setStroke(dp(1), 0x44FFFFFF);
        edgeHandle.setBackground(pillBg);
        edgeHandle.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) ->
                ViewCompat.setSystemGestureExclusionRects(v,
                        Collections.singletonList(new Rect(0, 0, r - l, b - t))));
        edgeHandle.setOnTouchListener((v, e) -> {
            if (e.getAction() == MotionEvent.ACTION_DOWN) {
                edgeDownX = e.getRawX();
                return true;
            } else if (e.getAction() == MotionEvent.ACTION_MOVE && edgeDownX >= 0) {
                if (e.getRawX() - edgeDownX > dp(18)) {
                    edgeDownX = -1f;
                    open();
                }
                return true;
            } else if (e.getAction() == MotionEvent.ACTION_UP) {
                if (edgeDownX >= 0) open();
                edgeDownX = -1f;
                return true;
            }
            return false;
        });
        LayoutParams handleLp = new LayoutParams(dp(24), dp(88), Gravity.START | Gravity.CENTER_VERTICAL);
        addView(edgeHandle, handleLp);

        refreshLabels();
    }

    private void addSectionTitle(Context ctx, String title) {
        TextView tv = new TextView(ctx);
        tv.setText(title);
        tv.setTextColor(0xFF94A3B8);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        panel.addView(tv, matchWrap(dp(6), dp(6)));
    }

    private Button addControlButton(Context ctx, String text, OnClickListener clickListener) {
        Button b = new Button(ctx);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(Color.WHITE);
        b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        b.setBackgroundColor(0xFF252B37);
        b.setPadding(dp(10), dp(8), dp(10), dp(8));
        b.setMinimumHeight(dp(40));
        b.setOnClickListener(clickListener);
        panel.addView(b, matchWrap(0, dp(7)));
        return b;
    }

    private LinearLayout.LayoutParams matchWrap(int top, int bottom) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.topMargin = top;
        lp.bottomMargin = bottom;
        return lp;
    }

    private void refreshLabels() {
        String res = ContainerManager.getResolutionPreset(getContext());
        String resLabel;
        if (ContainerManager.RES_NATIVE.equals(res)) {
            resLabel = "3200×2136 (原生)";
        } else if (ContainerManager.RES_HD.equals(res)) {
            resLabel = "2136×1424 (高清)";
        } else {
            resLabel = "1600×1068 (流畅)";
        }
        btnResToggle.setText("分辨率: " + resLabel);

        int dpi = ContainerManager.getDpiPreset(getContext());
        String dpiLabel = dpi < 120 ? "紧凑" : (dpi < 144 ? "适中" : (dpi < 180 ? "超大" : "巨大"));
        btnDpiToggle.setText("字体缩放: " + dpi + " DPI (" + dpiLabel + ")");

        int tier = listener != null ? listener.getRefreshTier() : 2;
        String hzLabel = tier == 2 ? "144Hz 满帧" : (tier == 1 ? "120Hz 均衡" : "60Hz 省电");
        btnRefreshToggle.setText("刷新率: " + hzLabel);

        int touchMode = listener != null ? listener.getTouchMode() : 1;
        String touchLabel = touchMode == 2 ? "虚拟触控(手指直拖)"
                : (touchMode == 3 ? "原生直触(应用处理)" : "触控板指针(双指滚动)");
        btnTouchMode.setText("触控模式: " + touchLabel);

        boolean ekShown = listener != null && listener.isExtraKeysShown();
        btnExtraKeys.setText("快捷键栏: " + (ekShown ? "已显示" : "已隐藏"));
    }

    private void updateMemoryBanner() {
        ActivityManager.MemoryInfo mi = ContainerManager.getMemoryInfo(getContext());
        double availGb = mi.availMem / (1024.0 * 1024.0 * 1024.0);
        double totalGb = mi.totalMem / (1024.0 * 1024.0 * 1024.0);
        int battery = -1;
        int hz = 0;
        try {
            BatteryManager bm = (BatteryManager) getContext().getSystemService(Context.BATTERY_SERVICE);
            if (bm != null) battery = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY);
        } catch (Exception ignored) {
        }
        try {
            if (getContext() instanceof Activity) {
                hz = Math.round(((Activity) getContext()).getWindowManager()
                        .getDefaultDisplay().getRefreshRate());
            }
        } catch (Exception ignored) {
        }
        String batteryText = battery >= 0 ? battery + "%" : "--";
        String hzText = hz > 0 ? hz + "Hz" : "--";
        tvMemStatus.setText(String.format("可用内存: %.2f / %.1f GB%s\n电量 %s · 刷新率 %s",
                availGb, totalGb, mi.lowMemory ? " [低内存预警]" : "", batteryText, hzText));
        tvMemStatus.setTextColor(availGb < 1.2 || mi.lowMemory ? 0xFFF87171 : 0xFFA3E635);
    }

    public void open() {
        if (isOpen) return;
        isOpen = true;
        refreshLabels();
        updateMemoryBanner();
        scrim.setVisibility(VISIBLE);
        panelScroll.setVisibility(VISIBLE);
        handler.removeCallbacks(memRefreshTask);
        handler.postDelayed(memRefreshTask, 2000);
    }

    public void close() {
        if (!isOpen) return;
        isOpen = false;
        handler.removeCallbacks(memRefreshTask);
        scrim.setVisibility(GONE);
        panelScroll.setVisibility(GONE);
    }

    private int dp(int v) {
        return (int) TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics());
    }
}
