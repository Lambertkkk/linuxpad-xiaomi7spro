package com.linuxpad;

import android.Manifest;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.Environment;
import android.view.View;
import android.widget.Button;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;

import androidx.annotation.NonNull;
import androidx.appcompat.app.AlertDialog;
import androidx.appcompat.app.AppCompatActivity;

import java.io.File;
import java.util.ArrayList;
import java.util.List;

/**
 * 首次引导页：检测 rootfs、导入本地 *.tar.zst 镜像并展示 Android 17 / 澎湃 OS 4 ADB 必做配置。
 */
public class OnboardingActivity extends AppCompatActivity {
    private static final int REQ_STORAGE = 1001;

    private static final String ADB_COMMANDS =
            "adb shell \"/system/bin/device_config set_sync_disabled_for_tests persistent\"\n" +
            "adb shell \"/system/bin/device_config put activity_manager max_phantom_processes 2147483647\"";

    private TextView tvStorageInfo;
    private TextView tvImportLog;
    private ProgressBar progressImport;
    private Button btnPickRootfs;
    private Button btnLaunchDesktop;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        if (ContainerManager.isRootfsInstalled(this)) {
            goToDesktop();
            return;
        }

        setContentView(R.layout.activity_onboarding);

        tvStorageInfo = findViewById(R.id.tv_storage_info);
        tvImportLog = findViewById(R.id.tv_import_log);
        progressImport = findViewById(R.id.progress_import);
        btnPickRootfs = findViewById(R.id.btn_pick_rootfs);
        btnLaunchDesktop = findViewById(R.id.btn_launch_desktop);

        TextView tvAdb = findViewById(R.id.tv_adb_commands);
        tvAdb.setText(ADB_COMMANDS);

        double freeGb = ContainerManager.getAvailableStorageGB(this);
        tvStorageInfo.setText(String.format("私有目录可用存储空间: %.2f GB（建议 >= 10 GB）", freeGb));

        btnPickRootfs.setOnClickListener(v -> ensureStoragePermissionAndPick());

        findViewById(R.id.btn_copy_adb).setOnClickListener(v -> {
            ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
            if (cm != null) {
                cm.setPrimaryClip(ClipData.newPlainText("LinuxPad ADB", ADB_COMMANDS));
                Toast.makeText(this, "已复制 ADB 防杀配置命令", Toast.LENGTH_SHORT).show();
            }
        });

        btnLaunchDesktop.setOnClickListener(v -> goToDesktop());
    }

    private void ensureStoragePermissionAndPick() {
        if (checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{
                    Manifest.permission.READ_EXTERNAL_STORAGE,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE
            }, REQ_STORAGE);
            return;
        }
        showDownloadTarZstPicker();
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, @NonNull String[] permissions, @NonNull int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == REQ_STORAGE && grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            showDownloadTarZstPicker();
        } else {
            Toast.makeText(this, "需要存储权限以读取 /sdcard/Download/ 中的镜像文件", Toast.LENGTH_LONG).show();
        }
    }

    private void showDownloadTarZstPicker() {
        File downloadDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS);
        File[] files = downloadDir != null ? downloadDir.listFiles() : null;
        List<File> zstFiles = new ArrayList<>();
        if (files != null) {
            for (File f : files) {
                if (f.isFile() && f.getName().endsWith(".tar.zst")) {
                    zstFiles.add(f);
                }
            }
        }

        if (zstFiles.isEmpty()) {
            new AlertDialog.Builder(this)
                    .setTitle("未找到 *.tar.zst 镜像")
                    .setMessage("请将构建好的 debian12-pad-rootfs.tar.zst 放入 /sdcard/Download/ 目录后重试。")
                    .setPositiveButton("确定", null)
                    .show();
            return;
        }

        String[] names = new String[zstFiles.size()];
        for (int i = 0; i < zstFiles.size(); i++) {
            File f = zstFiles.get(i);
            names[i] = f.getName() + String.format(" (%.0f MB)", f.length() / (1024.0 * 1024.0));
        }

        new AlertDialog.Builder(this)
                .setTitle("选择 Debian 12 黄金镜像")
                .setItems(names, (dialog, which) -> startImport(zstFiles.get(which)))
                .setNegativeButton("取消", null)
                .show();
    }

    private void startImport(File archive) {
        btnPickRootfs.setEnabled(false);
        btnLaunchDesktop.setEnabled(false);
        progressImport.setVisibility(View.VISIBLE);
        progressImport.setProgress(0);
        tvImportLog.setText("开始导入: " + archive.getAbsolutePath() + "\n");

        ContainerManager.importRootfsAsync(this, archive, new ContainerManager.ImportCallback() {
            @Override
            public void onLog(String line) {
                runOnUiThread(() -> tvImportLog.append(line + "\n"));
            }

            @Override
            public void onProgress(int percent) {
                runOnUiThread(() -> progressImport.setProgress(percent));
            }

            @Override
            public void onFinished(boolean success, String message) {
                runOnUiThread(() -> {
                    tvImportLog.append("\n" + message + "\n");
                    btnPickRootfs.setEnabled(true);
                    btnLaunchDesktop.setEnabled(success);
                    Toast.makeText(OnboardingActivity.this, message, Toast.LENGTH_LONG).show();
                });
            }
        });
    }

    private void goToDesktop() {
        startActivity(new Intent(this, MainActivity.class));
        finish();
    }
}
