#!/usr/bin/env bash
# بناء أبلكيشن أندرويد لكل محل — بيشتغل جوه GitHub Actions
set -uo pipefail
URL="${URL:-https://yaqeen-shop.yaqeen-studio.workers.dev}"
BT="${BUILD_TOKEN:?BUILD_TOKEN missing}"
KSP="${KS_PASS:?KS_PASS missing}"
export KSP
KS="${KS_FILE:?KS_FILE missing}"
GHREPO="${GH_REPO:-mhmdmohamed958-blip/yaqeen-shop-apps}"
TOOLS="${ANDROID_TOOLS:-$HOME/bt/android-14}"
JAR="${ANDROID_JAR:-$HOME/plat/android-34/android.jar}"
AAPT2="$TOOLS/aapt2"; ZIPALIGN="$TOOLS/zipalign"; APKSIGNER="$TOOLS/apksigner"; D8="$TOOLS/d8"
for f in "$AAPT2" "$ZIPALIGN" "$APKSIGNER" "$D8" "$JAR"; do
  [ -e "$f" ] || { echo "missing $f"; exit 1; }
done
# ---------- Java 17 (d8/apksigner محتاجينه) ----------
if [ -n "${JAVA_HOME:-}" ] && "$JAVA_HOME/bin/java" -version 2>&1 | grep -q '"17'; then
  :
else
  for j in /usr/lib/jvm/*17* /usr/lib/jvm/*-17-* /usr/lib/jvm/*17*/; do
    if [ -x "$j/bin/java" ]; then export JAVA_HOME="$j"; break; fi
  done
fi
[ -n "${JAVA_HOME:-}" ] && export PATH="$JAVA_HOME/bin:$PATH"
echo "java: $(java -version 2>&1 | head -1)"
WORK="${WORK:-$(mktemp -d)}"; mkdir -p "$WORK"
echo "work: $WORK"

if [ -n "${JOB_JSON:-}" ]; then JOBS="$JOB_JSON"; else JOBS=$(curl -sS -H "x-build-token: $BT" "$URL/api/apk/queue"); fi
COUNT=$(printf '%s' "$JOBS" | python3 -c 'import json,sys
try: print(len(json.load(sys.stdin).get("jobs",[])))
except Exception: print(0)')
echo "jobs: $COUNT"
[ "$COUNT" = "0" ] && exit 0

printf '%s' "$JOBS" | python3 -c 'import json,sys
d=json.load(sys.stdin)
for j in d.get("jobs",[]):
  print("\t".join([j.get("slug",""),j.get("name",""),j.get("pkg",""),str(j.get("vc",1)),j.get("storeUrl",""),j.get("iconUrl","")]))' > "$WORK/jobs.tsv"

notify() {
  curl -sS --max-time 20 -X POST -H "x-build-token: $BT" -H 'content-type: application/json' \
    -d "$1" "$URL/api/apk/job" >/dev/null 2>&1 || true
}

FAILED=0
while IFS=$'\t' read -r slug name pkg vc store icon; do
  [ -z "$slug" ] && continue
  echo "=== building $slug | $name | $pkg | vc=$vc"
  D="$WORK/$slug"
  rm -rf "$D"; mkdir -p "$D/src" "$D/res/values" "$D/gen" "$D/classes" "$D/dex"
  for dd in mdpi hdpi xhdpi xxhdpi xxxhdpi; do mkdir -p "$D/res/mipmap-$dd"; done

  # ---------- أيقونة ----------
  SRCICON=""
  if [ -n "$icon" ]; then
    curl -sS --max-time 30 -o "$D/icon_src" "$icon" 2>/dev/null && [ -s "$D/icon_src" ] && SRCICON="$D/icon_src"
  fi
  [ -z "$SRCICON" ] && SRCICON="$(dirname "$0")/default-icon.png"
  if command -v convert >/dev/null 2>&1; then
    for pair in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
      dens=${pair%%:*}; sz=${pair##*:}
      convert "$SRCICON" -resize "${sz}x${sz}^" -gravity center -extent "${sz}x${sz}" "PNG32:$D/res/mipmap-$dens/ic_launcher.png" 2>/dev/null \
        || cp "$(dirname "$0")/default-icon.png" "$D/res/mipmap-$dens/ic_launcher.png"
    done
  else
    for dens in mdpi hdpi xhdpi xxhdpi xxxhdpi; do
      cp "$(dirname "$0")/default-icon.png" "$D/res/mipmap-$dens/ic_launcher.png"
    done
  fi

  # ---------- اسم التطبيق ----------
  SAFE_NAME=$(printf '%s' "$name" | python3 -c 'import sys,html;print(html.escape(sys.stdin.read().strip()) or "محلك")')
  printf '<?xml version="1.0" encoding="utf-8"?>\n<resources><string name="app_name">%s</string></resources>\n' "$SAFE_NAME" > "$D/res/values/strings.xml"

  # ---------- المانيفست ----------
  cat > "$D/AndroidManifest.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$pkg">
  <uses-permission android:name="android.permission.INTERNET"/>
  <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>
  <application android:label="@string/app_name" android:icon="@mipmap/ic_launcher" android:allowBackup="true" android:supportsRtl="true" android:usesCleartextTraffic="false" android:theme="@android:style/Theme.Light.NoTitleBar">
    <activity android:name=".MainActivity" android:exported="true" android:configChanges="orientation|screenSize|keyboardHidden|screenLayout">
      <intent-filter>
        <action android:name="android.intent.action.MAIN"/>
        <category android:name="android.intent.category.LAUNCHER"/>
      </intent-filter>
    </activity>
  </application>
</manifest>
EOF

  # ---------- الكود ----------
  cat > "$D/src/MainActivity.java" <<EOF
package $pkg;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.view.Gravity;
import android.view.ViewGroup;
import android.view.View;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;

public class MainActivity extends Activity {
  private static final String HOME = "$store";
  private static final String HOST_OK = "yaqeen-studio.workers.dev";
  private WebView web;
  private FrameLayout root;
  private LinearLayout errBox;
  private ProgressBar bar;

  @Override
  protected void onCreate(Bundle b) {
    super.onCreate(b);
    root = new FrameLayout(this);
    web = new WebView(this);
    WebSettings s = web.getSettings();
    s.setJavaScriptEnabled(true);
    s.setDomStorageEnabled(true);
    s.setLoadWithOverviewMode(true);
    s.setUseWideViewPort(true);
    s.setBuiltInZoomControls(false);
    s.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
    web.setBackgroundColor(Color.WHITE);
    web.setWebViewClient(new WebViewClient() {
      @Override
      public boolean shouldOverrideUrlLoading(WebView v, String u) {
        try {
          Uri x = Uri.parse(u);
          String sch = x.getScheme() == null ? "" : x.getScheme();
          String host = x.getHost() == null ? "" : x.getHost();
          if (sch.startsWith("http") && host.endsWith(HOST_OK)) return false;
          Intent i = new Intent(Intent.ACTION_VIEW, x);
          i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
          startActivity(i);
          return true;
        } catch (Exception e) {
          return true;
        }
      }
      @Override
      public void onPageFinished(WebView v, String u) {
        if (bar != null) bar.setVisibility(View.GONE);
        if (errBox != null) errBox.setVisibility(View.GONE);
        web.setVisibility(View.VISIBLE);
      }
      @Override
      public void onReceivedError(WebView v, WebResourceRequest r, WebResourceError e) {
        if (Build.VERSION.SDK_INT >= 23 && r != null && r.isForMainFrame()) showErr();
      }
      @Override
      public void onReceivedError(WebView v, int code, String desc, String u) {
        showErr();
      }
    });
    web.setWebChromeClient(new WebChromeClient());
    root.addView(web, new FrameLayout.LayoutParams(-1, -1));
    bar = new ProgressBar(this);
    FrameLayout.LayoutParams bp = new FrameLayout.LayoutParams(-2, -2, Gravity.CENTER);
    root.addView(bar, bp);
    setContentView(root);
    if (b == null) web.loadUrl(HOME);
  }

  private void showErr() {
    if (errBox != null) { errBox.setVisibility(View.VISIBLE); return; }
    errBox = new LinearLayout(this);
    errBox.setOrientation(LinearLayout.VERTICAL);
    errBox.setGravity(Gravity.CENTER);
    errBox.setBackgroundColor(Color.WHITE);
    TextView t = new TextView(this);
    t.setText("مفيش نت دلوقتي");
    t.setTextSize(20);
    t.setGravity(Gravity.CENTER);
    t.setTextColor(Color.parseColor("#17130f"));
    TextView t2 = new TextView(this);
    t2.setText("اتأكد من الاتصال وجرب تاني");
    t2.setTextSize(14);
    t2.setGravity(Gravity.CENTER);
    t2.setTextColor(Color.parseColor("#7d7368"));
    Button btn = new Button(this);
    btn.setText("جرب تاني");
    btn.setOnClickListener(new View.OnClickListener() {
      public void onClick(View v) {
        errBox.setVisibility(View.GONE);
        web.setVisibility(View.VISIBLE);
        web.loadUrl(HOME);
      }
    });
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
    lp.topMargin = 16;
    errBox.addView(t);
    errBox.addView(t2);
    errBox.addView(btn, lp);
    root.addView(errBox, new FrameLayout.LayoutParams(-1, -1));
    web.setVisibility(View.GONE);
  }

  @Override
  public void onBackPressed() {
    if (web != null && web.canGoBack()) web.goBack();
    else super.onBackPressed();
  }
}
EOF

  "$AAPT2" compile --dir "$D/res" -o "$D/res.zip" 2>"$D/aapt.log" || { echo "aapt2 compile failed"; tail -5 "$D/aapt.log"; notify "{\"slug\":\"$slug\",\"status\":\"failed\",\"note\":\"res\"}"; FAILED=1; continue; }
  "$AAPT2" link -o "$D/base.apk" -I "$JAR" --manifest "$D/AndroidManifest.xml" -R "$D/res.zip" --java "$D/gen" --auto-add-overlay --min-sdk-version 21 --target-sdk-version 29 --version-code "$vc" --version-name "1.0" 2>"$D/link.log" || { echo "aapt2 link failed"; tail -5 "$D/link.log"; notify "{\"slug\":\"$slug\",\"status\":\"failed\",\"note\":\"link\"}"; FAILED=1; continue; }

  find "$D/gen" -name '*.java' > "$D/srcs.txt"
  echo "$D/src/MainActivity.java" >> "$D/srcs.txt"
  javac -encoding UTF-8 -source 8 -target 8 -nowarn -bootclasspath "$JAR" -classpath "$JAR" -d "$D/classes" @"$D/srcs.txt" 2>"$D/javac.log" || { echo "javac failed"; tail -8 "$D/javac.log"; notify "{\"slug\":\"$slug\",\"status\":\"failed\",\"note\":\"javac\"}"; FAILED=1; continue; }

  find "$D/classes" -name '*.class' > "$D/classes.txt"
  "$D8" --release --min-api 21 --lib "$JAR" --output "$D/dex" $(cat "$D/classes.txt") 2>"$D/d8.log" || { echo "d8 failed"; tail -8 "$D/d8.log"; notify "{\"slug\":\"$slug\",\"status\":\"failed\",\"note\":\"d8\"}"; FAILED=1; continue; }

  cp "$D/base.apk" "$D/unsigned.apk"
  ( cd "$D/dex" && zip -q "$D/unsigned.apk" classes.dex )
  "$ZIPALIGN" -f -p 4 "$D/unsigned.apk" "$D/aligned.apk" || { echo "zipalign failed"; notify "{\"slug\":\"$slug\",\"status\":\"failed\",\"note\":\"zip\"}"; FAILED=1; continue; }
  "$APKSIGNER" sign --ks "$KS" --ks-pass env:KSP --key-pass env:KSP --out "$D/$slug.apk" "$D/aligned.apk" 2>"$D/sign.log" || { echo "sign failed"; tail -5 "$D/sign.log"; notify "{\"slug\":\"$slug\",\"status\":\"failed\",\"note\":\"sign\"}"; FAILED=1; continue; }
  "$APKSIGNER" verify "$D/$slug.apk" >/dev/null 2>&1 || { echo "verify failed"; notify "{\"slug\":\"$slug\",\"status\":\"failed\",\"note\":\"verify\"}"; FAILED=1; continue; }
  echo "built: $(stat -c%s "$D/$slug.apk") bytes"

  if command -v gh >/dev/null 2>&1 && [ -n "${GH_TOKEN:-}" ]; then
    gh release view "$slug" --repo "$GHREPO" >/dev/null 2>&1 || gh release create "$slug" --repo "$GHREPO" --title "$name" --notes "تطبيق $name" >/dev/null 2>&1
    gh release upload "$slug" "$D/$slug.apk" --repo "$GHREPO" --clobber >/dev/null 2>&1 || { echo "upload failed"; notify "{\"slug\":\"$slug\",\"status\":\"failed\",\"note\":\"upload\"}"; FAILED=1; continue; }
  else
    echo "no gh token — skipping upload"
    FAILED=1; continue
  fi

  notify "{\"slug\":\"$slug\",\"status\":\"ready\",\"vc\":$vc}"
  echo "done: $slug"
done < "$WORK/jobs.tsv"
exit $FAILED
