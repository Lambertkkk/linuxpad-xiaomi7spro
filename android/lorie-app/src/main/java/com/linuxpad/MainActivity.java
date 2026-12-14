package com.linuxpad;

import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.view.Display;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.view.inputmethod.InputMethodManager;
import android.widget.FrameLayout;
import android.widget.Toast;

import com.termux.x11.LoriePreferences;

/**
 * LinuxPad 主画布：继承自 Termux:X11 MainActivity，保留原生触控/键鼠/剪贴板透传并集成 ControlDrawer。
 */
public class MainActivity extends com.termux.x11.MainActivity {
    private ControlDrawer controlDrawer;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        if (!ContainerManager.isRootfsInstalled(this)) {
            super.onCreate(savedInstanceState);
            startActivity(new Intent(this, OnboardingActivity.class));
            finish();
            return;
        }

        super.onCreate(savedInstanceState);

        applyRefreshRatePreference(ContainerManager.isHighRefreshEnabled(this));
        applyResolutionPreset(ContainerManager.getResolutionPreset(this));
        com.termux.x11.CmdEntryPoint.setAppContext(this);
        // 容器启动统一交给 onResume 的 ensureContainerRunning()，
        // 这里不再重复调用，否则 onCreate 与 onResume 会拉起两套容器。

        FrameLayout rootFrame = findViewById(com.termux.x11.R.id.frame);
        if (rootFrame != null) {
            controlDrawer = new ControlDrawer(this, new ControlDrawer.Listener() {
                @Override
                public void onResolutionSelected(String resolution) {
                    applyResolutionPreset(resolution);
                    Toast.makeText(MainActivity.this, "已切换分辨率: " + resolution, Toast.LENGTH_SHORT).show();
                }

                @Override
                public void onDpiSelected(int dpi) {
                    ContainerManager.runInContainerAsync(MainActivity.this,
                            "sed -i 's/name=\"DPI\" type=\"int\" value=\"[0-9]*\"/name=\"DPI\" type=\"int\" value=\"" + dpi + "\"/' " +
                            "/home/dev/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml /etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml 2>/dev/null; " +
                            "su -s /bin/bash dev -c 'xfconf-query -c xsettings -p /Xft/DPI -s " + dpi + " 2>/dev/null || true'");
                    Toast.makeText(MainActivity.this, "字体缩放已调至 " + dpi + " DPI", Toast.LENGTH_SHORT).show();
                }

                @Override
                public void onRefreshRateToggled(boolean highRefresh) {
                    applyRefreshRatePreference(highRefresh);
                    Toast.makeText(MainActivity.this,
                            "刷新率已切至 " + (highRefresh ? "144Hz 满帧" : "60Hz 省电"),
                            Toast.LENGTH_SHORT).show();
                }

                @Override
                public void onTouchModeCycle() {
                    // Lorie InputMode: 1=TRACKPAD, 2=SIMULATED_TOUCH, 3=TOUCH(raw)
                    int next = getTouchMode() >= 3 ? 1 : getTouchMode() + 1;
                    if (prefs != null) {
                        prefs.touchMode.put(String.valueOf(next));
                    }
                    String label = next == 2 ? "虚拟触控(手指直拖)"
                            : (next == 3 ? "原生直触(应用处理)" : "触控板指针(双指滚动)");
                    Toast.makeText(MainActivity.this,
                            "触控模式: " + label,
                            Toast.LENGTH_SHORT).show();
                }

                @Override
                public void onExtraKeysToggled(boolean show) {
                    if (prefs != null) {
                        prefs.showAdditionalKbd.put(show);
                    }
                    toggleExtraKeys(show, false);
                }

                @Override
                public void onToggleKeyboard() {
                    InputMethodManager imm = (InputMethodManager) getSystemService(INPUT_METHOD_SERVICE);
                    if (imm != null) {
                        imm.toggleSoftInput(InputMethodManager.SHOW_FORCED, 0);
                    }
                }

                @Override
                public void onOpenPreferences() {
                    startActivity(new Intent(MainActivity.this, LoriePreferences.class)
                            .setAction(Intent.ACTION_MAIN));
                }

                // runInContainerAsync 的环境没有会话 DBUS 地址，GUI 程序需要在命令里
                // 从运行中的 xfwm4 进程环境取出，否则 xfce4-terminal 等无法启动。
                private static final String DBUS_EXPORT =
                        "export DBUS_SESSION_BUS_ADDRESS=$(tr '\\0' '\\n' < /proc/$(pgrep -n xfwm4)/environ | grep '^DBUS_SESSION_BUS_ADDRESS=' | cut -d= -f2-); "
                        + "export XDG_RUNTIME_DIR=/tmp/runtime-dev; ";

                @Override
                public void onLaunchTerminal() {
                    ContainerManager.runInContainerAsync(MainActivity.this,
                            DBUS_EXPORT + "su -s /bin/bash dev -c 'DISPLAY=:0 xfce4-terminal >/dev/null 2>&1 &'");
                }

                @Override
                public void onLaunchChromium() {
                    ContainerManager.runInContainerAsync(MainActivity.this,
                            DBUS_EXPORT + "su -s /bin/bash dev -c 'DISPLAY=:0 /usr/local/bin/chromium-pad >/dev/null 2>&1 &'");
                }

                @Override
                public void onLaunchSsh() {
                    ContainerManager.runInContainerAsync(MainActivity.this,
                            DBUS_EXPORT + "su -s /bin/bash dev -c 'DISPLAY=:0 xfce4-terminal --title=WinPC-SSH -e \"ssh winpc\" >/dev/null 2>&1 &'");
                }

                @Override
                public void onLaunchFiles() {
                    ContainerManager.runInContainerAsync(MainActivity.this,
                            DBUS_EXPORT + "su -s /bin/bash dev -c 'DISPLAY=:0 thunar >/dev/null 2>&1 &'");
                }

                @Override
                public void onRestartDesktop() {
                    LinuxDaemonService.restartDesktop(MainActivity.this);
                }

                @Override
                public void onStopAndExit() {
                    LinuxDaemonService.stopContainer(MainActivity.this);
                    finishAffinity();
                }

                @Override
                public int getTouchMode() {
                    if (prefs == null) return 1;
                    try {
                        int m = Integer.parseInt(prefs.touchMode.get());
                        return (m >= 1 && m <= 3) ? m : 1;
                    } catch (Exception e) {
                        return 1;
                    }
                }

                @Override
                public boolean isExtraKeysShown() {
                    return prefs != null && prefs.showAdditionalKbd.get();
                }
            });
            rootFrame.addView(controlDrawer, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        }
    }

    @Override
    public void onResume() {
        super.onResume();
        // 从后台切回、或进程被系统回收后重建时，容器可能已经不在了。
        // 这里主动补一次启动，避免出现「打开 App 却一直黑屏 / not connected」。
        LinuxDaemonService.ensureContainerRunning(this);
        if (service == null) {
            com.termux.x11.CmdEntryPoint.setAppContext(this);
            com.termux.x11.CmdEntryPoint.resendStartBroadcast();
        }
    }

    private void applyRefreshRatePreference(boolean highRefresh) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return;
        Display display = getWindowManager().getDefaultDisplay();
        if (display == null) return;
        Display.Mode target = null;
        for (Display.Mode m : display.getSupportedModes()) {
            if (highRefresh) {
                if (target == null || m.getRefreshRate() > target.getRefreshRate()) {
                    target = m;
                }
            } else {
                if (Math.abs(m.getRefreshRate() - 60f) < 2f) {
                    target = m;
                    break;
                }
            }
        }
        if (target != null) {
            WindowManager.LayoutParams lp = getWindow().getAttributes();
            lp.preferredDisplayModeId = target.getModeId();
            getWindow().setAttributes(lp);
        }
    }

    private void applyResolutionPreset(String resolution) {
        if (prefs == null) return;
        prefs.fullscreen.put(true);
        prefs.hideCutout.put(true);
        prefs.displayStretch.put(true);
        prefs.displayResolutionMode.put("exact");
        prefs.displayResolutionExact.put(resolution);
    }
}
