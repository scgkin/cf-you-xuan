package local.cfyouxuan

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.*
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.*
import kotlin.concurrent.thread

// CF优选 Android 版：XIU2/CloudflareSpeedTest 的原生图形壳子，不修改测速核心。
// cfst 由官方源码 v2.3.5 以 GOOS=android/arm64 未修改编译，打包为 libcfst.so。

data class Params(var n: Int, var t: Int, var tl: Int, var tlr: Double,
                  var sl: Double, var dn: Int, var dt: Int) {
    fun args() = listOf("-n", "$n", "-t", "$t", "-tl", "$tl", "-tll", "5",
        "-tlr", "%.2f".format(Locale.US, tlr), "-sl", "%.2f".format(Locale.US, sl),
        "-dn", "$dn", "-dt", "$dt", "-p", "0")
}

data class Preset(val id: String, val name: String, val desc: String, val p: Params)
data class Source(val id: String, val name: String, val desc: String, val url: String?)
data class Row(val ip: String, val sent: Int, val recv: Int, val loss: Double,
               val latency: Double, val speed: Double, val colo: String) {
    val copyLine get() = "$ip:443#$colo-${"%.1f".format(Locale.US, speed)}MBs"
}

class MainActivity : Activity() {
    private val presets = listOf(
        Preset("fast", "快速", "先拿到一批可用 IP，日常随手测", Params(200, 4, 200, 0.20, 0.0, 10, 8)),
        Preset("strict", "严选", "延迟≤100ms、零丢包、速度≥5MB/s；全国通用，按本地网络实测，可能较慢或无结果",
            Params(500, 10, 100, 0.0, 5.0, 20, 10)),
        Preset("deep", "深度", "更多候选、更长下载测速，重要节点细筛", Params(500, 10, 150, 0.0, 3.0, 30, 15)),
    )
    private val sources = listOf(
        Source("official", "Cloudflare 官方网段（内置）", "官方 IPv4 地址段抽样，最稳，默认", null),
        Source("ipdb", "IPDB 最佳 CF", "ymyuuu/IPDB", "https://raw.githubusercontent.com/ymyuuu/IPDB/main/bestcf.txt"),
        Source("svip", "SVIP-S 高速优选", "svip-s/cloudflare_ip · 陕西移动环境测", "https://raw.githubusercontent.com/svip-s/cloudflare_ip/main/best_ips.txt"),
        Source("lancelot", "LancelotRar 电信前100", "LancelotRar/best-cf-ips · 电信线路扫描", "https://raw.githubusercontent.com/LancelotRar/best-cf-ips/main/best-cf-ip-scanned-top100.txt"),
        Source("cleanip", "CleanIP 三网聚合", "cleanip.io · 电信/联通/移动", "https://cleanip.io/api/cf-best-ip?format=txt"),
        Source("hubbylei", "Hubbylei 精选", "hubbylei/bestcf", "https://raw.githubusercontent.com/hubbylei/bestcf/main/bestcf.txt"),
        Source("ahang", "阿杭优选", "ahang39/router", "https://raw.githubusercontent.com/ahang39/router/main/all.txt"),
        Source("cfnew", "CFnew ProxyIP 实测库", "byJoey/cfnew-ipdb · 量大自动抽样", "https://raw.githubusercontent.com/byJoey/cfnew-ipdb/main/all.txt"),
    )

    private var preset = presets[1]
    private var params = preset.p.copy()
    private var results: List<Row> = emptyList()
    private var proc: Process? = null
    @Volatile private var cancelled = false

    private lateinit var stageText: TextView
    private lateinit var msgText: TextView
    private lateinit var bar: ProgressBar
    private lateinit var startBtn: Button
    private lateinit var stopBtn: Button
    private lateinit var proxyOff: CheckBox
    private lateinit var warnBox: TextView
    private lateinit var resultBox: LinearLayout
    private lateinit var historyBox: LinearLayout
    private val sourceBoxes = mutableMapOf<String, CheckBox>()
    private val paramBoxes = mutableMapOf<String, EditText>()
    private val presetCards = mutableListOf<LinearLayout>()

    private val dark get() = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
    private val bg get() = if (dark) Color.rgb(18, 18, 20) else Color.rgb(246, 247, 249)
    private val cardBg get() = if (dark) Color.rgb(32, 32, 36) else Color.WHITE
    private val textMain get() = if (dark) Color.rgb(242, 242, 245) else Color.rgb(28, 28, 30)
    private val textSub get() = if (dark) Color.rgb(168, 168, 176) else Color.rgb(110, 110, 118)
    private val orange = Color.rgb(246, 130, 31)
    private val orangeDark = Color.rgb(232, 92, 5)

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private fun rounded(fill: Int, radius: Int = 16, stroke: Int? = null, strokeW: Int = 1) =
        GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(radius).toFloat()
            setColor(fill)
            if (stroke != null) setStroke(dp(strokeW), stroke)
        }

    private fun card(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = rounded(cardBg)
        elevation = dp(2).toFloat()
        setPadding(dp(18), dp(16), dp(18), dp(16))
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(14) }
    }

    private fun label(text: String, size: Float = 15f, bold: Boolean = false,
                      color: Int = textMain) = TextView(this).apply {
        this.text = text; textSize = size; setTextColor(color)
        if (bold) typeface = Typeface.DEFAULT_BOLD
        setLineSpacing(0f, 1.25f)
    }

    private fun pillButton(text: String, primary: Boolean = false) = Button(this).apply {
        this.text = text; textSize = 15f; isAllCaps = false
        setTextColor(if (primary) Color.WHITE else textMain)
        background = if (primary)
            GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT, intArrayOf(orange, orangeDark)).apply {
                cornerRadius = dp(14).toFloat()
            }
        else rounded(if (dark) Color.rgb(44, 44, 50) else Color.rgb(238, 239, 242), 14)
        setPadding(dp(18), dp(10), dp(18), dp(10))
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(10); topMargin = dp(8) }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bg)
            setPadding(dp(18), dp(22), dp(18), dp(28))
        }
        root.addView(header())
        root.addView(presetSection())
        root.addView(sourceSection())
        root.addView(paramSection())
        root.addView(proxySection())
        root.addView(actionSection())
        root.addView(statusSection())
        warnBox = label("⚠️ 本次结果延迟异常低，很可能测速时代理没关干净，结果不可信。关掉代理后重新测。")
            .apply {
                background = rounded(if (dark) Color.rgb(66, 30, 30) else Color.rgb(253, 236, 236), 14,
                    Color.rgb(229, 115, 115))
                setPadding(dp(16), dp(14), dp(16), dp(14))
                visibility = View.GONE
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(12) }
            }
        root.addView(warnBox)
        root.addView(resultSection())
        root.addView(historySection())
        root.addView(label(
            "结果只保存在这台手机上 · 测速核心源仓库：github.com/XIU2/CloudflareSpeedTest v2.3.5（GPL-3.0），本 App 只是图形壳子",
            12f, color = textSub).apply {
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(18) }
        })
        setContentView(ScrollView(this).apply { addView(root); setBackgroundColor(bg) })
        refreshPresetCards()
        loadHistory()
    }

    private fun header(): View {
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val icon = TextView(this).apply {
            text = "⚡"; textSize = 24f; gravity = Gravity.CENTER; setTextColor(Color.WHITE)
            background = GradientDrawable(GradientDrawable.Orientation.TL_BR,
                intArrayOf(orange, orangeDark)).apply { cornerRadius = dp(14).toFloat() }
            layoutParams = LinearLayout.LayoutParams(dp(52), dp(52))
        }
        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(2), 0, 0)
            addView(label("CF优选", 27f, bold = true))
            addView(label("在你自己的网络上测 Cloudflare 最快 IP", 14f, color = textSub))
        }
        row.addView(icon); row.addView(texts)
        return row
    }

    private fun presetSection(): View {
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        for (p in presets) {
            val c = card().apply {
                addView(label(p.name, 17f, bold = true))
                addView(label(p.desc, 13.5f, color = textSub).apply {
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
                    ).apply { topMargin = dp(4) }
                })
                setOnClickListener {
                    if (proc == null) { preset = p; params = p.p.copy(); fillParams(); refreshPresetCards() }
                }
            }
            presetCards.add(c)
            box.addView(c)
        }
        return box
    }

    private fun refreshPresetCards() {
        presets.forEachIndexed { i, p ->
            presetCards[i].background = if (p.id == preset.id)
                rounded(cardBg, 16, orange, 2)
            else rounded(cardBg, 16, if (dark) Color.rgb(52, 52, 58) else Color.rgb(228, 229, 233))
        }
    }

    private fun sourceSection(): View {
        val c = card()
        c.addView(label("候选 IP 库（可多选）", 16f, bold = true))
        val prefs = getSharedPreferences("cf", MODE_PRIVATE)
        val saved = (prefs.getString("sources", "official") ?: "official").split(",").toSet()
        for (s in sources) {
            val cb = CheckBox(this).apply {
                text = "${s.name}\n${s.desc}"
                textSize = 14.5f; setTextColor(textMain)
                isChecked = saved.contains(s.id)
                setPadding(dp(6), dp(8), 0, dp(8))
                setOnCheckedChangeListener { _, _ ->
                    val ids = sourceBoxes.filterValues { it.isChecked }.keys
                    if (ids.isEmpty()) { sourceBoxes["official"]?.isChecked = true; return@setOnCheckedChangeListener }
                    prefs.edit().putString("sources", ids.joinToString(",")).apply()
                }
            }
            sourceBoxes[s.id] = cb
            c.addView(cb)
        }
        c.addView(label("第三方列表的测试地区、运营商、排名可能失效，只作候选池；最终以你本地实测为准。拉库需要能连外网，测速前仍要关代理。",
            12.5f, color = textSub))
        return c
    }

    private fun paramSection(): View {
        val c = card()
        c.addView(label("高级参数（可改，选档位会自动填入）", 16f, bold = true))
        val fields = listOf("n" to "并发", "t" to "延迟探测次数", "tl" to "延迟上限ms",
            "tlr" to "丢包上限(0-1)", "sl" to "速度下限MB/s", "dn" to "下载测速个数", "dt" to "单个测速秒")
        for ((key, name) in fields) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(8) }
            }
            row.addView(label(name, 14f, color = textSub).apply {
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            })
            val et = EditText(this).apply {
                inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL
                textSize = 15f; setTextColor(textMain); gravity = Gravity.CENTER
                background = rounded(if (dark) Color.rgb(44, 44, 50) else Color.rgb(238, 239, 242), 10)
                layoutParams = LinearLayout.LayoutParams(dp(110), dp(44))
            }
            paramBoxes[key] = et
            row.addView(et)
            c.addView(row)
        }
        fillParams()
        return c
    }

    private fun fillParams() {
        paramBoxes["n"]?.setText("${params.n}")
        paramBoxes["t"]?.setText("${params.t}")
        paramBoxes["tl"]?.setText("${params.tl}")
        paramBoxes["tlr"]?.setText("${params.tlr}")
        paramBoxes["sl"]?.setText("${params.sl}")
        paramBoxes["dn"]?.setText("${params.dn}")
        paramBoxes["dt"]?.setText("${params.dt}")
    }

    private fun readParams(): Params {
        fun i(k: String, d: Int, lo: Int, hi: Int) =
            (paramBoxes[k]?.text?.toString()?.toIntOrNull() ?: d).coerceIn(lo, hi)
        fun f(k: String, d: Double, lo: Double, hi: Double) =
            (paramBoxes[k]?.text?.toString()?.toDoubleOrNull() ?: d).coerceIn(lo, hi)
        val d = preset.p
        return Params(i("n", d.n, 10, 1000), i("t", d.t, 1, 20), i("tl", d.tl, 20, 1000),
            f("tlr", d.tlr, 0.0, 1.0), f("sl", d.sl, 0.0, 50.0),
            i("dn", d.dn, 1, 100), i("dt", d.dt, 1, 30))
    }

    private fun proxySection(): View {
        val c = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = rounded(if (dark) Color.rgb(58, 48, 22) else Color.rgb(255, 248, 225), 14,
                Color.rgb(230, 200, 122))
            setPadding(dp(16), dp(14), dp(16), dp(14))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(14) }
        }
        proxyOff = CheckBox(this).apply {
            text = "测速前请先关闭代理 / VPN（小火箭、Clash 等全部关掉），否则测出来的是代理的线路，不是你家宽带的。确认已关闭再勾选。"
            textSize = 14.5f; setTextColor(textMain)
            setOnCheckedChangeListener { _, _ -> refreshStart() }
        }
        c.addView(proxyOff)
        return c
    }

    private fun actionSection(): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(16) }
        }
        startBtn = pillButton("勾选上面确认后开始优选", primary = true).apply {
            textSize = 17f; typeface = Typeface.DEFAULT_BOLD
            isEnabled = false; alpha = 0.55f
            layoutParams = LinearLayout.LayoutParams(0, dp(56), 1f)
            setOnClickListener { start() }
        }
        stopBtn = pillButton("停止").apply {
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(dp(96), dp(56)).apply { leftMargin = dp(12) }
            setOnClickListener {
                cancelled = true
                proc?.destroy()
                if (proc == null) resetUi("已取消")
            }
        }
        row.addView(startBtn); row.addView(stopBtn)
        return row
    }

    private fun refreshStart() {
        val on = proxyOff.isChecked && proc == null
        startBtn.isEnabled = on
        startBtn.alpha = if (on) 1f else 0.55f
        startBtn.text = if (proxyOff.isChecked) "开始优选" else "勾选上面确认后开始优选"
    }

    private fun statusSection(): View {
        val c = card()
        stageText = label("", 15f, bold = true)
        bar = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(10)
            ).apply { topMargin = dp(10); bottomMargin = dp(10) }
        }
        msgText = label("", 14.5f, color = textSub)
        c.addView(stageText); c.addView(bar); c.addView(msgText)
        return c
    }

    private fun resultSection(): View {
        val c = card()
        c.addView(label("测速结果", 16f, bold = true))
        resultBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        resultBox.addView(label("还没有结果\n选好档位，关代理，点开始优选", 14f, color = textSub).apply {
            gravity = Gravity.CENTER; setPadding(0, dp(22), 0, dp(22))
        })
        c.addView(resultBox)
        val btns = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        btns.addView(pillButton("复制前 5 个").apply { setOnClickListener { copyTop(5) } })
        btns.addView(pillButton("复制前 10 个").apply { setOnClickListener { copyTop(10) } })
        btns.addView(pillButton("复制全部").apply { setOnClickListener { copyTop(999) } })
        c.addView(btns)
        val btns2 = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        btns2.addView(pillButton("分享结果").apply { setOnClickListener { share() } })
        c.addView(btns2)
        return c
    }

    private fun historySection(): View {
        val c = card()
        val head = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        head.addView(label("历史记录", 16f, bold = true).apply {
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        })
        head.addView(pillButton("清空").apply {
            setOnClickListener {
                File(filesDir, "history.json").delete()
                historyBox.removeAllViews()
                historyBox.addView(label("暂无历史", 14f, color = textSub))
            }
        })
        c.addView(head)
        historyBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        c.addView(historyBox)
        return c
    }

    private fun start() {
        if (proc != null) return
        cancelled = false
        startBtn.isEnabled = false; startBtn.alpha = 0.55f
        stopBtn.visibility = View.VISIBLE
        warnBox.visibility = View.GONE
        stageText.text = "拉取候选 IP 库"
        msgText.text = "正在拉取所选 IP 库…"
        bar.visibility = View.VISIBLE; bar.isIndeterminate = true
        val picked = sources.filter { sourceBoxes[it.id]?.isChecked == true }
        val p = readParams()
        thread {
            val (file, note) = buildCandidates(picked)
            runOnUiThread {
                if (cancelled) { resetUi("已取消"); return@runOnUiThread }
                if (file == null) { resetUi(note); return@runOnUiThread }
                msgText.text = note
                launch(file, p)
            }
        }
    }

    private fun buildCandidates(picked: List<Source>): Pair<File?, String> {
        val lines = mutableListOf<String>()
        val seen = mutableSetOf<String>()
        val notes = mutableListOf<String>()
        val ipRe = Regex("""\b(?:\d{1,3}\.){3}\d{1,3}\b""")
        for (s in picked) {
            if (s.url == null) {
                try {
                    assets.open("ip.txt").bufferedReader().readLines()
                        .filter { it.isNotEmpty() && seen.add(it) }.forEach { lines.add(it) }
                } catch (_: Exception) { }
                continue
            }
            try {
                val conn = URL(s.url).openConnection() as HttpURLConnection
                conn.connectTimeout = 15000; conn.readTimeout = 25000
                val text = conn.inputStream.bufferedReader().readText()
                var added = 0
                for (m in ipRe.findAll(text)) {
                    val ip = m.value
                    if (ip.split(".").all { it.toInt() <= 255 } && seen.add(ip)) {
                        lines.add(ip); added++
                    }
                }
                notes.add("${s.name} +$added")
            } catch (_: Exception) {
                notes.add("${s.name} 拉取失败已跳过")
            }
        }
        if (lines.isEmpty())
            return null to "所选 IP 库全部拉取失败，检查网络后重试（测速前关代理，但拉库需要能连外网）"
        var out = lines
        val cap = 20000
        if (out.size > cap) {
            val stride = out.size.toDouble() / cap
            out = (0 until cap).map { out[(it * stride).toInt()] }.toMutableList()
            notes.add("候选过多已抽样 $cap")
        }
        val f = File(filesDir, "candidates.txt")
        f.writeText(out.joinToString("\n"))
        return f to "候选池：" + notes.joinToString(" · ")
    }

    private fun launch(ipFile: File, p: Params) {
        val runId = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val runDir = File(filesDir, "runs/$runId").apply { mkdirs() }
        val resultFile = File(runDir, "result.csv")
        val exe = File(applicationInfo.nativeLibraryDir, "libcfst.so")
        val cmd = listOf(exe.absolutePath) + p.args() +
                listOf("-f", ipFile.absolutePath, "-o", resultFile.absolutePath)
        val pb = ProcessBuilder(cmd).directory(runDir).redirectErrorStream(true)
        for (k in listOf("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"))
            pb.environment().remove(k)
        val started = System.currentTimeMillis()
        try {
            proc = pb.start()
        } catch (e: Exception) {
            proc = null; resetUi("启动测速核心失败：${e.message}"); return
        }
        stageText.text = "① 测延迟"
        thread {
            try {
                proc?.inputStream?.bufferedReader()?.forEachLine { raw -> onLine(raw, started) }
            } catch (_: Exception) { }
            proc?.waitFor()
            runOnUiThread { finish(runId, resultFile) }
        }
    }

    private fun onLine(raw: String, started: Long) {
        val line = raw.replace(Regex("\u001B\\[[0-9;]*[A-Za-z]"), "").trim()
        if (line.isEmpty()) return
        runOnUiThread {
            if (line.contains("开始延迟测速")) stageText.text = "① 测延迟"
            if (line.contains("开始下载测速")) stageText.text = "② 测下载速度"
            val m = Regex("""(\d+)\s*/\s*(\d+)""").find(line)
            if (m != null) {
                bar.isIndeterminate = false
                bar.max = maxOf(m.groupValues[2].toInt(), 1)
                bar.progress = m.groupValues[1].toInt()
                val avail = Regex("""可用[:：]\s*(\d+)""").find(line)
                msgText.text = "${m.groupValues[1]} / ${m.groupValues[2]}" +
                        (avail?.let { " · 可用 ${it.groupValues[1]}" } ?: "") +
                        " · 已用 ${(System.currentTimeMillis() - started) / 1000} 秒"
            }
        }
    }

    private fun finish(runId: String, resultFile: File) {
        proc = null
        if (cancelled) { resetUi("已取消，本次结果不计入历史"); return }
        results = parseCsv(resultFile)
        if (results.isEmpty()) {
            resetUi("测完了，但没有 IP 达到这一档条件，换快速档或放宽条件再测"); return
        }
        val warn = results.count { it.latency < 5 } * 2 >= results.size
        warnBox.visibility = if (warn) View.VISIBLE else View.GONE
        saveHistory(runId, warn)
        showResults()
        resetUi("测完，共 ${results.size} 个达标 IP")
    }

    private fun parseCsv(f: File): List<Row> {
        if (!f.exists()) return emptyList()
        return f.readLines().drop(1).filter { it.isNotEmpty() }.mapNotNull { line ->
            val c = line.split(",").map { it.trim() }
            if (c.size < 7 || c[0].isEmpty()) null
            else Row(c[0], c[1].toIntOrNull() ?: 0, c[2].toIntOrNull() ?: 0,
                c[3].toDoubleOrNull() ?: 0.0, c[4].toDoubleOrNull() ?: 0.0,
                c[5].toDoubleOrNull() ?: 0.0, c[6])
        }
    }

    private fun sorted() = results.sortedByDescending { it.speed }

    private fun showResults() {
        resultBox.removeAllViews()
        sorted().forEachIndexed { idx, r ->
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(12), dp(11), dp(12), dp(11))
                background = rounded(
                    if (idx == 0) (if (dark) Color.rgb(64, 42, 18) else Color.rgb(255, 241, 226))
                    else (if (dark) Color.rgb(40, 40, 46) else Color.rgb(247, 248, 250)), 12)
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(8) }
                setOnClickListener { copy(r.copyLine) }
            }
            val left = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                addView(label(r.ip, 15.5f, bold = true).apply {
                    typeface = Typeface.MONOSPACE
                })
                addView(label("${"%.1f".format(Locale.US, r.latency)} ms · 丢包 ${"%.0f".format(Locale.US, r.loss * 100)}% · ${r.colo}",
                    12.5f, color = textSub))
            }
            row.addView(left)
            row.addView(label("${"%.2f".format(Locale.US, r.speed)}\nMB/s", 15f, bold = true,
                color = Color.rgb(22, 163, 74)).apply { gravity = Gravity.END })
            resultBox.addView(row)
        }
        resultBox.addView(label("点任意一行复制该 IP", 12f, color = textSub).apply {
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(10) }
        })
    }

    private fun resetUi(msg: String) {
        msgText.text = msg
        bar.visibility = View.GONE
        stopBtn.visibility = View.GONE
        refreshStart()
    }

    private fun copy(s: String) {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText("cf", s))
        Toast.makeText(this, "已复制", Toast.LENGTH_SHORT).show()
    }

    private fun copyTop(n: Int) {
        if (results.isEmpty()) return
        copy(sorted().take(n).joinToString("\n") { it.copyLine })
    }

    private fun share() {
        if (results.isEmpty()) return
        val text = sorted().joinToString("\n") { it.copyLine }
        startActivity(Intent.createChooser(
            Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"; putExtra(Intent.EXTRA_TEXT, text)
            }, "分享优选结果"))
    }

    private fun saveHistory(runId: String, warn: Boolean) {
        val arr = try {
            JSONArray(File(filesDir, "history.json").readText())
        } catch (_: Exception) { JSONArray() }
        val entry = JSONObject().apply {
            put("id", runId); put("time", System.currentTimeMillis())
            put("preset", preset.name); put("warn", warn)
            put("results", JSONArray(results.map { r ->
                JSONObject().apply {
                    put("ip", r.ip); put("sent", r.sent); put("recv", r.recv)
                    put("loss", r.loss); put("latency", r.latency)
                    put("speed", r.speed); put("colo", r.colo)
                }
            }))
        }
        val out = JSONArray().put(entry)
        for (i in 0 until minOf(arr.length(), 49)) out.put(arr.get(i))
        File(filesDir, "history.json").writeText(out.toString())
        loadHistory()
    }

    private fun loadHistory() {
        historyBox.removeAllViews()
        val arr = try {
            JSONArray(File(filesDir, "history.json").readText())
        } catch (_: Exception) { JSONArray() }
        if (arr.length() == 0) {
            historyBox.addView(label("暂无历史", 14f, color = textSub)); return
        }
        val fmt = SimpleDateFormat("MM-dd HH:mm", Locale.US)
        for (i in 0 until minOf(arr.length(), 10)) {
            val e = arr.getJSONObject(i)
            val rs = e.getJSONArray("results")
            val first = if (rs.length() > 0) rs.getJSONObject(0) else null
            val warn = e.optBoolean("warn")
            val tv = label(
                "${fmt.format(Date(e.getLong("time")))} · ${e.getString("preset")}" +
                (if (warn) " · ⚠️疑似走代理" else "") +
                " · ${rs.length()} 个 · 最快 ${first?.optString("ip")} " +
                "${"%.1f".format(Locale.US, first?.optDouble("speed") ?: 0.0)}MB/s",
                13.5f)
            tv.setPadding(0, dp(9), 0, dp(9))
            tv.setOnClickListener {
                results = (0 until rs.length()).map { j ->
                    val r = rs.getJSONObject(j)
                    Row(r.getString("ip"), r.getInt("sent"), r.getInt("recv"),
                        r.getDouble("loss"), r.getDouble("latency"),
                        r.getDouble("speed"), r.getString("colo"))
                }
                warnBox.visibility = if (warn) View.VISIBLE else View.GONE
                showResults()
                msgText.text = "已载入历史结果（${results.size} 个）"
            }
            historyBox.addView(tv)
        }
    }
}
