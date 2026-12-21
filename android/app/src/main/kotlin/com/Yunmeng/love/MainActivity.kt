package com.Yunmeng.love
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.text.Html
import android.text.Spanned
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.charset.Charset
import java.util.Locale
import kotlin.concurrent.thread

/**
 * 应用入口 Activity，同时承载安卓端所需的系统原生能力。
 *
 * 打开链接、选择文件等能力依赖系统组件，统一由本 Activity 通过 MethodChannel 提供。
 */
class MainActivity : FlutterActivity() {

    companion object {
        /** 与 Dart 侧约定的通道名称 */
        private const val CHANNEL_NAME = "com.Yunmeng.love/native"

        /** 朗读事件通道：原生侧向 Dart 回传「读完 / 出错」 */
        private const val TTS_EVENT_CHANNEL_NAME = "com.Yunmeng.love/native_tts"

        /** 选择书籍文件夹的请求码 */
        private const val REQUEST_CODE_PICK_BOOK_FOLDER = 4101

        /** 选择导出文件保存位置的请求码 */
        private const val REQUEST_CODE_CREATE_DOCUMENT = 4102
    }

    /** 等待系统文件夹选择器返回结果的回调 */
    private var pendingFolderPickResult: MethodChannel.Result? = null

    /** 等待系统文档保存选择器返回结果的回调 */
    private var pendingDocumentSaveResult: MethodChannel.Result? = null

    /** 待写入公共存储的本地文件路径 */
    private var pendingDocumentSourcePath: String? = null

    /** 系统 TTS 引擎，首次朗读前惰性创建 */
    private var ttsEngine: TextToSpeech? = null

    /** 引擎是否已完成初始化 */
    private var ttsInitialized = false

    /** 引擎初始化失败后不再重试，避免每次点击都重新绑定服务 */
    private var ttsInitFailed = false

    /** 等待引擎初始化结果的 Dart 侧调用 */
    private var ttsPendingInitResult: MethodChannel.Result? = null

    /** 向 Dart 回传播读事件的通道 */
    private var ttsEventChannel: MethodChannel? = null

    /** 当前正在朗读的语句标识，用于过滤已被顶掉的旧语句回调 */
    private var ttsActiveUtterance: String? = null

    /** 朗读音量（引擎没有 setVolume，只能随每段朗读参数下发） */
    private var ttsVolume = 1.0f

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 朗读事件只需要原生 -> Dart 单向回传，Dart 侧的调用统一走主通道
        ttsEventChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            TTS_EVENT_CHANNEL_NAME
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // 在系统浏览器中打开链接
                    "openUrl" -> result.success(openUrl(call.argument("url")))
                    // 查询当前是否已获得「安装未知应用」授权
                    "canInstallPackages" -> result.success(canInstallPackages())
                    // 跳转到系统的「安装未知应用」授权页面
                    "openInstallPermissionSettings" -> result.success(openInstallPermissionSettings())
                    // 拉起系统安装程序安装指定路径的安装包
                    "installApk" -> installApkAsync(call.argument("path"), result)
                    // 读取剪贴板中的 HTML 富文本
                    "readClipboardHtml" -> result.success(readClipboardHtml())
                    // 以 HTML 富文本写入剪贴板
                    "writeClipboardHtml" -> result.success(
                        writeClipboardHtml(
                            call.argument("text"),
                            call.argument("html"),
                        )
                    )
                    // 把导出文件写入用户选择的公共位置
                    "saveFileToDocument" -> saveFileToDocument(
                        call.argument("path"),
                        call.argument("fileName"),
                        call.argument("mimeType"),
                        result
                    )
                    // 选择书籍文件夹，返回目录树 URI
                    "pickBookFolder" -> pickBookFolder(result)
                    // 列出授权目录下的章节文件
                    "listChapterFiles" -> listChapterFiles(call.argument("treeUri"), result)
                    // 读取授权文件的字节内容
                    "readFileBytes" -> readFileBytes(call.argument("uri"), result)
                    // 用系统字符集解码文本字节（导入 GBK/GB2312 文本时使用）
                    "decodeTextBytes" -> decodeTextBytes(
                        call.argument("bytes"),
                        call.argument("charset"),
                        result
                    )
                    // 以下为阅读模式听书用的系统 TTS 能力
                    "ttsInit" -> ensureTtsAsync(result)
                    "ttsIsLanguageAvailable" -> result.success(
                        ttsIsLanguageAvailable(call.argument("language"))
                    )
                    "ttsSetLanguage" -> result.success(
                        ttsSetLanguage(call.argument("language"))
                    )
                    "ttsSetSpeechRate" -> result.success(
                        ttsSetSpeechRate(call.argument("rate"))
                    )
                    "ttsSetPitch" -> result.success(
                        ttsSetPitch(call.argument("pitch"))
                    )
                    "ttsSetVolume" -> result.success(
                        ttsSetVolume(call.argument("volume"))
                    )
                    "ttsSpeak" -> result.success(ttsSpeak(call.argument("text")))
                    "ttsStop" -> result.success(ttsStop())
                    else -> result.notImplemented()
                }
            }
    }

    /** 在系统浏览器中打开链接，成功发起跳转返回 true */
    private fun openUrl(url: String?): Boolean {
        if (url.isNullOrEmpty()) return false

        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    /**
     * 是否已获得「安装未知应用」授权。
     *
     * 安卓 8.0 起该授权按应用逐个授予，未授权时无法拉起安装程序，
     * 更早的版本无此限制，直接视为已授权。
     */
    private fun canInstallPackages(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    /** 跳转到系统的「安装未知应用」授权页面，成功发起跳转返回 true */
    private fun openInstallPermissionSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false

        return try {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName"),
                )
            )
            true
        } catch (e: Exception) {
            false
        }
    }

    /**
     * 拉起系统安装程序安装指定路径的安装包，成功发起跳转返回 true。
     *
     * 安装包位于应用外部存储私有目录，需通过 FileProvider 转换为 content:// 地址传递给安装程序。
     */
    private fun installApkAsync(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrEmpty() || !canInstallPackages()) {
            result.success(false)
            return
        }

        val source = File(path)
        if (!source.exists()) {
            result.success(false)
            return
        }

        // 转换 content:// 地址涉及可能的大文件复制，放到后台线程避免阻塞界面
        thread {
            val uri = shareableApkUri(source)
            runOnUiThread {
                if (uri == null) {
                    result.success(false)
                    return@runOnUiThread
                }
                val launched = try {
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/vnd.android.package-archive")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(intent)
                    true
                } catch (e: Exception) {
                    false
                }
                result.success(launched)
            }
        }
    }

    /**
     * 转换为可交给安装程序的 content:// 地址。
     *
     * 安装包不在 FileProvider 配置的目录范围内时（例如落在公共下载目录），
     * 先复制到应用缓存目录再共享，避免直接抛 IllegalArgumentException。
     */
    private fun shareableApkUri(file: File): Uri? {
        try {
            return FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        } catch (e: IllegalArgumentException) {
            // 目录不在共享范围，继续走缓存复制的兜底分支
        }

        return try {
            val shareDir = File(cacheDir, "apk_share")
            if (!shareDir.exists() && !shareDir.mkdirs()) return null
            val target = File(shareDir, file.name)
            file.inputStream().use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            }
            FileProvider.getUriForFile(this, "$packageName.fileprovider", target)
        } catch (e: Exception) {
            null
        }
    }

    // ================= 文件夹导入（SAF） =================

    /**
     * 拉起系统文件夹选择器。
     *
     * 安卓 11 起应用无法直接枚举共享存储中的任意目录，只能通过 SAF 获得
     * content:// 授权。这里返回目录树 URI，后续按 URI 列目录、按 URI 读取文件。
     */
    private fun pickBookFolder(result: MethodChannel.Result) {
        if (pendingFolderPickResult != null) {
            result.error("picker_busy", "已有正在进行的文件夹选择", null)
            return
        }

        pendingFolderPickResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                )
            }
            startActivityForResult(intent, REQUEST_CODE_PICK_BOOK_FOLDER)
        } catch (e: Exception) {
            pendingFolderPickResult = null
            result.error("picker_unavailable", e.message, null)
        }
    }

    /**
     * 弹出系统文档保存选择器，让用户决定导出文件落到公共存储的哪个位置。
     * 与文件夹选择一样，同一时间只允许一个待处理请求。
     */
    private fun saveFileToDocument(
        path: String?,
        fileName: String?,
        mimeType: String?,
        result: MethodChannel.Result
    ) {
        if (path.isNullOrBlank()) {
            result.error("invalid_args", "path 不能为空", null)
            return
        }
        val sourceFile = File(path)
        if (!sourceFile.isFile || !sourceFile.canRead()) {
            result.error("file_unavailable", "待导出的文件不存在或不可读", null)
            return
        }
        if (pendingDocumentSaveResult != null) {
            result.error("picker_busy", "已有保存请求正在处理", null)
            return
        }

        val displayName = if (fileName.isNullOrBlank()) sourceFile.name else fileName
        val resolvedMime = if (mimeType.isNullOrBlank()) "application/octet-stream" else mimeType

        pendingDocumentSaveResult = result
        pendingDocumentSourcePath = sourceFile.absolutePath
        try {
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = resolvedMime
                putExtra(Intent.EXTRA_TITLE, displayName)
            }
            startActivityForResult(intent, REQUEST_CODE_CREATE_DOCUMENT)
        } catch (e: Exception) {
            clearPendingDocumentSave()
            result.error("picker_unavailable", e.message, null)
        }
    }

    /** 清空待处理的文档保存请求 */
    private fun clearPendingDocumentSave() {
        pendingDocumentSaveResult = null
        pendingDocumentSourcePath = null
    }

    private fun handleDocumentCreated(
        rc: Int,
        d: Intent?
    ) {
        val res = pendingDocumentSaveResult
        val src = pendingDocumentSourcePath
        clearPendingDocumentSave()
        val picked = if (rc == Activity.RESULT_OK) d else null
        val uri = if (picked == null) null else picked.data
        if (res == null || uri == null || src == null) {
            if (res != null) res.success(null)
            return
        }
        writeUri(File(src), uri, res)
    }

    private fun writeUri(f: File, u: Uri, r: MethodChannel.Result) {
        // 导出包可能有几十兆，拷贝必须放在工作线程，
        // 否则会在回调线程上把界面卡住甚至触发 ANR
        thread {
            var failure: Exception? = null
            try {
                val o = contentResolver.openOutputStream(u)
                if (o == null) throw IOException()
                o.use { out -> FileInputStream(f).use { it.copyTo(out) } }
            } catch (e: Exception) {
                failure = e
            }
            val error = failure
            runOnUiThread {
                if (error == null) {
                    r.success(u.toString())
                } else {
                    r.error("write_failed", error.message, null)
                }
            }
        }
    }

    // 文档保存结果处理入口
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)

        if (requestCode == REQUEST_CODE_CREATE_DOCUMENT) {
            handleDocumentCreated(resultCode, data)
            return
        }

        if (requestCode != REQUEST_CODE_PICK_BOOK_FOLDER) return

        val result = pendingFolderPickResult ?: return
        pendingFolderPickResult = null

        val treeUri = data?.data
        if (resultCode != Activity.RESULT_OK || treeUri == null) {
            result.success(null)
            return
        }

        // 申请持久读权限，避免进程重启后再次访问该目录被拒绝
        try {
            contentResolver.takePersistableUriPermission(
                treeUri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
        } catch (_: SecurityException) {
            // 授权失败不影响本次导入
        }

        result.success(
            mapOf(
                "uri" to treeUri.toString(),
                "name" to queryFolderDisplayName(treeUri),
            )
        )
    }

    /**
     * 列出授权目录下根级文件与一层子目录中的 txt/docx。
     *
     * 目录规则：根级文件没有分卷，一层子目录名作为分卷名。
     */
    private fun listChapterFiles(treeUri: String?, result: MethodChannel.Result) {
        if (treeUri.isNullOrEmpty()) {
            result.success(emptyList<Map<String, String>>())
            return
        }

        val tree = Uri.parse(treeUri)
        thread {
            val files = mutableListOf<Map<String, String>>()
            try {
                val rootDocumentUri = DocumentsContract.buildDocumentUriUsingTree(
                    tree,
                    DocumentsContract.getTreeDocumentId(tree)
                )
                val children = queryChildren(tree, rootDocumentUri)

                // 根级文件视为无分卷章节
                children.filter { !it.isDirectory }.forEach {
                    addChapterFile(it, "", files)
                }

                // 一层子目录视为分卷
                children.filter { it.isDirectory }.forEach { dir ->
                    if (dir.name.startsWith(".")) return@forEach
                    queryChildren(tree, dir.uri)
                        .filter { !it.isDirectory }
                        .forEach { addChapterFile(it, dir.name, files) }
                }
            } catch (e: Exception) {
                runOnUiThread { result.error("list_failed", e.message, null) }
                return@thread
            }

            runOnUiThread { result.success(files) }
        }
    }

    /** 读取授权文件的全部字节内容 */
    private fun readFileBytes(uriString: String?, result: MethodChannel.Result) {
        if (uriString.isNullOrEmpty()) {
            result.success(null)
            return
        }

        thread {
            val bytes = try {
                contentResolver.openInputStream(Uri.parse(uriString))?.use { it.readBytes() }
            } catch (e: Exception) {
                runOnUiThread { result.error("read_failed", e.message, null) }
                return@thread
            }

            runOnUiThread { result.success(bytes) }
        }
    }

    /**
     * 用系统字符集解码文本字节。
     *
     * Flutter 侧只内置 UTF-8，GBK/GB2312 编码的文本无法在 Dart 里正确解码，
     * 交给系统字符集表处理；[charset] 缺省或不被支持时退回 GB18030，
     * 它能覆盖 GBK 与 GB2312 的全部字符。
     */
    private fun decodeTextBytes(
        bytes: ByteArray?,
        charset: String?,
        result: MethodChannel.Result
    ) {
        if (bytes == null || bytes.isEmpty()) {
            result.success(null)
            return
        }

        thread {
            val text = try {
                val name = charset?.takeIf { it.isNotEmpty() } ?: "GB18030"
                val decoder = try {
                    Charset.forName(name)
                } catch (_: Exception) {
                    Charset.forName("GB18030")
                }
                String(bytes, decoder)
            } catch (e: Exception) {
                runOnUiThread { result.error("decode_failed", e.message, null) }
                return@thread
            }

            runOnUiThread { result.success(text) }
        }
    }

    /** 查询目录的直接子项 */
    private fun queryChildren(treeUri: Uri, parentUri: Uri): List<SafChild> {
        val parentId = DocumentsContract.getDocumentId(parentUri)
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
        )

        val children = mutableListOf<SafChild>()
        contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val documentId = cursor.getString(0) ?: continue
                val name = cursor.getString(1) ?: continue
                val isDirectory =
                    cursor.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR
                // 文件大小用于上层在读取前跳过超大文件，取不到时记为 -1
                val size = if (cursor.isNull(3)) -1L else cursor.getLong(3)

                children.add(
                    SafChild(
                        uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId),
                        name = name,
                        isDirectory = isDirectory,
                        size = size,
                    )
                )
            }
        }
        return children
    }

    /** 查询目录自身的显示名 */
    private fun queryFolderDisplayName(treeUri: Uri): String {
        val documentUri = DocumentsContract.buildDocumentUriUsingTree(
            treeUri,
            DocumentsContract.getTreeDocumentId(treeUri)
        )
        contentResolver.query(
            documentUri,
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null,
            null,
            null
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                cursor.getString(0)?.takeIf { it.isNotEmpty() }?.let { return it }
            }
        }

        // 查询不到时退回目录 ID 中冒号后的部分
        val documentId = DocumentsContract.getTreeDocumentId(treeUri)
        return documentId.substringAfter(':', documentId)
    }

    /** 把受支持的章节文件加入结果列表 */
    private fun addChapterFile(
        child: SafChild,
        volumeName: String,
        out: MutableList<Map<String, String>>
    ) {
        // 跳过隐藏文件
        if (child.name.startsWith(".")) return

        // 只处理 txt 和 docx 文件
        val extension = child.name.substringAfterLast('.', "").lowercase()
        if (extension != "txt" && extension != "docx") return

        out.add(
            mapOf(
                "uri" to child.uri.toString(),
                "fileName" to child.name,
                "volumeName" to volumeName,
                "size" to child.size.toString(),
            )
        )
    }

    /** SAF 目录子项的查询结果 */
    private data class SafChild(
        val uri: Uri,
        val name: String,
        val isDirectory: Boolean,
        val size: Long,
    )

    // ================= 剪贴板富文本 =================

    /** 获取系统剪贴板服务 */
    private fun clipboardManager(): ClipboardManager =
        getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    /**
     * 读取剪贴板中的 HTML 内容。
     *
     * 优先使用 ClipData 自带的 text/html；没有 HTML 时，
     * 若文本是带样式的 Spanned，则转换为 HTML 以尽量保留粗体、颜色等格式。
     * 纯文本或无内容时返回 null，由 Dart 侧回退为纯文本解析。
     */
    private fun readClipboardHtml(): String? {
        val clip = clipboardManager().primaryClip ?: return null
        if (clip.itemCount == 0) return null

        val item = clip.getItemAt(0)
        val html = item.htmlText
        if (!html.isNullOrEmpty()) return html

        val text = item.text
        if (text is Spanned && text.isNotEmpty()) {
            return Html.toHtml(text, Html.TO_HTML_PARAGRAPH_LINES_CONSECUTIVE)
        }
        return null
    }

    /**
     * 以 HTML 富文本写入剪贴板。
     *
     * 同时写入纯文本与 HTML，便于纯文本目标和富文本目标分别取用。
     */
    private fun writeClipboardHtml(text: String?, html: String?): Boolean {
        if (text.isNullOrEmpty() && html.isNullOrEmpty()) return false

        return try {
            val clip = if (!html.isNullOrEmpty()) {
                ClipData.newHtmlText("yunmeng", text ?: "", html)
            } else {
                ClipData.newPlainText("yunmeng", text)
            }
            clipboardManager().setPrimaryClip(clip)
            true
        } catch (e: Exception) {
            false
        }
    }

    // ================= 听书朗读（系统 TTS） =================

    /**
     * 惰性初始化系统 TTS 引擎。
     *
     * 引擎初始化是异步的，这里把 Dart 侧的调用挂起，等 OnInitListener 回调后再回传结果；
     * 初始化失败后不再重试，交由 Dart 侧提示「设备不支持朗读」。
     */
    private fun ensureTtsAsync(result: MethodChannel.Result) {
        if (ttsInitialized) {
            result.success(true)
            return
        }
        if (ttsInitFailed) {
            result.success(false)
            return
        }
        if (ttsPendingInitResult != null) {
            result.error("tts_busy", "语音引擎正在初始化", null)
            return
        }

        ttsPendingInitResult = result
        runOnUiThread {
            try {
                ttsEngine = TextToSpeech(applicationContext) { status ->
                    val initialized = status == TextToSpeech.SUCCESS
                    ttsInitialized = initialized
                    ttsInitFailed = !initialized
                    if (initialized) attachTtsListener()
                    val pending = ttsPendingInitResult
                    ttsPendingInitResult = null
                    runOnUiThread { pending?.success(initialized) }
                }
            } catch (e: Exception) {
                ttsInitFailed = true
                val pending = ttsPendingInitResult
                ttsPendingInitResult = null
                pending?.success(false)
            }
        }
    }

    /** 挂上朗读进度回调，把「读完 / 出错」回传给 Dart */
    private fun attachTtsListener() {
        ttsEngine?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}

            override fun onDone(utteranceId: String?) {
                // 只认当前这一段：被新段落顶掉的旧语句读完不算读完
                if (utteranceId == null || utteranceId != ttsActiveUtterance) return
                ttsActiveUtterance = null
                runOnUiThread { ttsEventChannel?.invokeMethod("onComplete", null) }
            }

            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) {
                notifyTtsError(utteranceId, "朗读出错")
            }

            override fun onError(utteranceId: String?, errorCode: Int) {
                notifyTtsError(utteranceId, "朗读出错：$errorCode")
            }
        })
    }

    /** 只把当前语句的错误回传给 Dart，被顶掉的旧语句保持静默 */
    private fun notifyTtsError(utteranceId: String?, message: String) {
        if (utteranceId == null || utteranceId != ttsActiveUtterance) return
        ttsActiveUtterance = null
        runOnUiThread { ttsEventChannel?.invokeMethod("onError", message) }
    }

    /** 把 zh-CN / zh_CN / zh 一类写法解析成 Locale */
    private fun parseTtsLocale(language: String?): Locale? {
        if (language.isNullOrBlank()) return null
        val parts = language.replace('_', '-').split('-')
        return if (parts.size >= 2 && parts[1].isNotEmpty()) {
            Locale(parts[0], parts[1])
        } else {
            Locale(parts[0])
        }
    }

    /** 查询系统是否具备该语言的语音数据 */
    private fun ttsIsLanguageAvailable(language: String?): Boolean {
        val engine = ttsEngine ?: return false
        val locale = parseTtsLocale(language) ?: return false
        return try {
            engine.isLanguageAvailable(locale) >= TextToSpeech.LANG_AVAILABLE
        } catch (e: Exception) {
            false
        }
    }

    /** 设置朗读语言，成功返回 true */
    private fun ttsSetLanguage(language: String?): Boolean {
        val engine = ttsEngine ?: return false
        val locale = parseTtsLocale(language) ?: return false
        return try {
            engine.setLanguage(locale) >= TextToSpeech.LANG_AVAILABLE
        } catch (e: Exception) {
            false
        }
    }

    /** 设置语速，引擎 1.0 为最快 */
    private fun ttsSetSpeechRate(rate: Double?): Boolean {
        val engine = ttsEngine ?: return false
        if (rate == null) return false
        return try {
            engine.setSpeechRate(rate.toFloat()) == TextToSpeech.SUCCESS
        } catch (e: Exception) {
            false
        }
    }

    /** 设置音调 */
    private fun ttsSetPitch(pitch: Double?): Boolean {
        val engine = ttsEngine ?: return false
        if (pitch == null) return false
        return try {
            engine.setPitch(pitch.toFloat()) == TextToSpeech.SUCCESS
        } catch (e: Exception) {
            false
        }
    }

    /**
     * 记录朗读音量。
     *
     * 系统引擎没有提供设置音量的接口，音量只能随每段朗读的 params 一起下发，
     * 因此这里只做记录，在 [ttsSpeak] 组装 Bundle 时读取。
     */
    private fun ttsSetVolume(volume: Double?): Boolean {
        if (volume == null) return false
        ttsVolume = volume.toFloat().coerceIn(0f, 1f)
        return true
    }

    /** 朗读一段文本，新的朗读会顶掉尚未读完的旧段落 */
    private fun ttsSpeak(text: String?): Boolean {
        val engine = ttsEngine ?: return false
        if (!ttsInitialized || text.isNullOrBlank()) return false

        val utteranceId = "qw-${System.nanoTime()}"
        ttsActiveUtterance = utteranceId
        return try {
            val params = Bundle().apply {
                putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, ttsVolume)
            }
            // QUEUE_FLUSH：阅读模式一次只念一段，新段落应立刻接替上一段
            val started =
                engine.speak(text, TextToSpeech.QUEUE_FLUSH, params, utteranceId) ==
                    TextToSpeech.SUCCESS
            if (!started) ttsActiveUtterance = null
            started
        } catch (e: Exception) {
            ttsActiveUtterance = null
            false
        }
    }

    /** 停止朗读并丢弃未读完的队列 */
    private fun ttsStop(): Boolean {
        ttsActiveUtterance = null
        val engine = ttsEngine ?: return true
        return try {
            engine.stop()
            true
        } catch (e: Exception) {
            true
        }
    }

    /** 释放 TTS 引擎与回调 */
    private fun releaseTts() {
        ttsActiveUtterance = null
        ttsInitialized = false
        ttsPendingInitResult = null
        val engine = ttsEngine
        ttsEngine = null
        try {
            engine?.stop()
            engine?.shutdown()
        } catch (_: Exception) {
            // 引擎已失效时忽略
        }
    }

    override fun onDestroy() {
        releaseTts()
        ttsEventChannel = null
        super.onDestroy()
    }
}
