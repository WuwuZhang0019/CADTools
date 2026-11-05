;;; =====================================================================
;;; one-click-simsun.lsp
;;; 一键统一宋体（YJST）：将当前图纸文字字体统一为宋体（SimSun）
;;;
;;; 日期：2026-11-05
;;; 状态：对象失败隔离与成功修改保留，原生 CAD 待复测
;;; 编码：开发源码 UTF-8（无 BOM）；CAD 加载请使用 output/gb2312/ 交付文件
;;;
;;; 依据：docs/AutoLISP一键统一宋体实施方案.md
;;; 命令：APPLOAD 加载本文件后执行 YJST；YJSTFIX 为兼容入口
;;; 约定：所有函数使用 OCS: 前缀（用户命令为 c:YJST）
;;;
;;; 只改变字体定义与文字内容中的有效字体切换指令；
;;; 不改字高、宽度、旋转、对齐、图层、颜色等任何其他数据；
;;; 不执行 ATTSYNC / ResetBlock / EXPLODE / SAVEAS / 自动保存；
;;; 不修改 FONTALT / FONTMAP / SECURELOAD / LISPSYS；
;;; 外部参照及其依赖样式跳过，不打开、不改写外部文件。
;;; =====================================================================

;;; 日期：2026-10-17。工具集每次会重新 load；初始化不得覆盖未处理的撤销状态。
(if (or (and (boundp '*OCS:Running*) *OCS:Running*)
        (and (boundp '*OCS:UndoMark*) *OCS:UndoMark*))
  (progn
    (princ "\n存在未结束操作或未关闭撤销分组。本次未重新加载，请先检查原恢复状态。")
    (exit)))
(if (or (and (boundp '*OCS:UndoDiagReactors*) *OCS:UndoDiagReactors*)
        (and (boundp '*OCS:UndoDiagActive*) *OCS:UndoDiagActive*))
  (vl-catch-all-apply 'OCS:undoDiagStop (list "script-reload")))
(if (and (boundp '*OCS:RefreshReactors*) *OCS:RefreshReactors*)
  (vl-catch-all-apply 'OCS:refreshStop (list "script-reload")))

(vl-load-com)

;;; =====================================================================
;;; AutoLISP 辅助函数：不依赖 Common Lisp 的 consp/stringp/error。
;;; Blocks 是 ActiveX 属性，直接调用 vla-get-Blocks 验证。
;;; 不能凭这些函数或属性/方法探针结果判断 CAD 厂商。
;;; =====================================================================

;; consp：(and (listp x) (not (atom x)))
;;   原子（数/串/符号/T/nil）会被 atom 视为 T，正好让空表 () 通过，
;;   标准 AutoLISP 里空表是 nil（atom=nil=()），consp 返 nil，
;;   我们的实现 (and (listp nil) (not (atom nil))) = (and T (not T)) = nil，一致。
(defun OCS:consp (x)
  (and (listp x) (not (atom x)))
)

;; stringp：用 type 返回的符号判断。各引擎行为不一，先探测再缓存。
;; 探测方法：(type "x") 的返回值比较。标准 AutoLISP 返回 SYM一笔 STR。
;; 无 type 时回退到：不是数、不是符号、不是 nil、能 strlen 则当作字符串。
(setq *OCS:StrType* nil)
(if (not (boundp '*OCS:StrType*))
  (setq *OCS:StrType* nil))
;; 探测：求 (type "abc")，若返回符号 STR 则用 type 判别；否则用回退法。
(if (not *OCS:StrType*)
  (progn
    (setq *OCS:StrType* (vl-catch-all-apply 'type (list "abc")))
    (if (vl-catch-all-error-p *OCS:StrType*)
      (setq *OCS:StrType* nil))
  )
)
(defun OCS:stringp (x)
  (if *OCS:StrType*
    (equal (type x) *OCS:StrType*)
    (and (not (numberp x))
         (not (atom x))
         (not (listp x))))
)

;; error：用 (exit) 硬退（引擎无 error 函数时）
(defun OCS:fail (msg)
  (setq *OCS:FailureMessage* msg)
  (princ (strcat "\nOCS 错误：" msg))
  (exit)
)

;; vlax-method-applicable-p 在某些克隆引擎上返 NIL 但方法实际可用：
;; OCS:methodOk 用试调一空参列表替代：能调通即认为可用。
(defun OCS:methodOk (obj meth / r)
  (setq r (vl-catch-all-apply meth (list obj)))
  (not (vl-catch-all-error-p r))
)
;; 改写预检里的接口检查；it was: (if (not (vlax-method-applicable-p doc 'GetBlocks))
;;   (setq res (OCS:addProblem res "error" "Blocks 集合接口不可用")))

;;; ------------------------- 全局状态 -------------------------
(setq *OCS:Version*      "0.2.28")
(setq *OCS:DiagnosticsVersion* "2026-11-05-object-isolation-v7")
(setq *OCS:TableContentCounts* nil)
(setq *OCS:ScanContext* nil)
(setq *OCS:CollectReverse* nil)
(setq *OCS:ClockStart* nil *OCS:PhaseStart* nil *OCS:PhaseName* nil *OCS:PhaseTimes* nil)
(setq *OCS:CheckOnly* nil *OCS:LastCheckReport* nil)
(setq *OCS:ConversionMode* nil)
(setq *OCS:CompactScan* nil)
(setq *OCS:Stage* "初始化")
(setq *OCS:FailureMessage* nil *OCS:ProbeStyle* nil *OCS:UndoAttempted* nil)
(setq *OCS:ProbeRegenPending* nil)
(setq *OCS:Plan*         nil)   ; 修改计划
(setq *OCS:Report*       nil)   ; 结构化报告
(setq *OCS:LastReport*   nil)   ; 最近一次运行（供调试/自动验收读取）
(setq *OCS:Running*      nil)   ; 重入保护
(setq *OCS:UndoMark*     nil)   ; 本次 Undo 分组标记
(setq *OCS:Wrote*        nil)   ; 分组内至少一次写入成功，才允许撤销
(setq *OCS:TempState*    nil)   ; 临时状态（锁定层、表格再生、OSMODE 等）
(setq *OCS:EscRequested* nil)   ; Esc/取消请求
(setq *OCS:FaultPoint*   nil)   ; 故障注入点（OCS:TestFault 用）
(setq *OCS:UnitFailures* nil *OCS:IsolationFatal* nil *OCS:IsolationBaseline* nil)

;;; 日期：2026-10-13。每次命令独立落盘；日志失败不得改变业务结果。
(setq *OCS:LogPath* nil *OCS:LogEncoding* nil *OCS:LogError* nil)
(setq *OCS:LogTail* nil *OCS:LogSeq* 0 *OCS:TraceActive* nil)
(setq *OCS:LogPending* nil *OCS:LogPendingCount* 0)
;;; 日期：2026-10-17。诊断入口才启用；保留独立日志路径，供命令结束后的撤销事件追加。
(setq *OCS:UndoDiagEnabled* nil *OCS:UndoDiagActive* nil *OCS:UndoDiagBusy* nil)
(setq *OCS:UndoDiagReactors* nil *OCS:UndoDiagSamples* nil *OCS:UndoDiagDoc* nil)
(setq *OCS:UndoDiagLog* nil *OCS:UndoDiagEncoding* nil *OCS:UndoDiagError* nil *OCS:UndoDiagTail* nil)
(setq *OCS:UndoDiagSeq* 0 *OCS:UndoDiagCommands* 0 *OCS:UndoDiagWrites* 0
      *OCS:UndoDiagDbEvents* 0 *OCS:UndoDiagDbLogged* 0 *OCS:UndoDiagCurrentCommand* "")
;;; 日期：2026-10-17。字体撤销后数据已恢复但显示滞后，独立监听相关对象再生显示。
(setq *OCS:RefreshReactors* nil *OCS:RefreshDoc* nil *OCS:RefreshActive* nil)
(setq *OCS:RefreshBusy* nil *OCS:RefreshDirty* nil *OCS:RefreshCommand* nil)
(setq *OCS:RefreshLog* nil *OCS:RefreshEncoding* nil *OCS:RefreshError* nil *OCS:RefreshSeq* 0)

(defun OCS:logVar (name / result)
  (setq result (vl-catch-all-apply 'getvar (list name)))
  (if (vl-catch-all-error-p result) nil result)
)

(defun OCS:logOpen (path mode)
  (if (= *OCS:LogEncoding* "UTF-8")
    (open path mode "utf8")
    (open path mode))
)

(defun OCS:logWriteBatch (lines fd / line)
  (foreach line lines (write-line line fd))
)

(defun OCS:logWriteLines (lines / fd result closed)
  (setq fd (OCS:logOpen *OCS:LogPath* "a"))
  (if fd
    (progn
      (setq result (vl-catch-all-apply 'OCS:logWriteBatch (list lines fd)))
      ;; 批次内写入失败也关闭文件，保留已写入的前序记录。
      (setq closed (vl-catch-all-apply 'close (list fd)))
      (cond
        ((vl-catch-all-error-p result) (vl-catch-all-error-message result))
        ((vl-catch-all-error-p closed) (vl-catch-all-error-message closed))
        (T nil)))
    "无法打开日志文件")
)

(defun OCS:logFlush ( / lines problem)
  (setq lines (reverse *OCS:LogPending*) *OCS:LogPending* nil *OCS:LogPendingCount* 0)
  (if (and lines *OCS:LogPath* (not *OCS:LogError*))
    (progn
      (setq problem (vl-catch-all-apply 'OCS:logWriteLines (list lines)))
      (if (vl-catch-all-error-p problem) (setq problem (vl-catch-all-error-message problem)))
      (if problem (setq *OCS:LogError* problem))))
  nil
)

(defun OCS:traceBody (event data / line)
  (setq *OCS:LogSeq* (1+ *OCS:LogSeq*))
  (setq line (vl-prin1-to-string
    (list *OCS:LogSeq* (OCS:logVar "MILLISECS") event *OCS:Stage* data)))
  (setq *OCS:LogTail* (append *OCS:LogTail* (list line)))
  (if (> (length *OCS:LogTail*) 40) (setq *OCS:LogTail* (cdr *OCS:LogTail*)))
  (setq *OCS:LogPending* (cons line *OCS:LogPending*)
        *OCS:LogPendingCount* (1+ *OCS:LogPendingCount*))
  ;; 日期：2026-10-13。普通读取每 64 条落盘；失败、恢复、阶段边界和结束立即落盘。
  (if (or (>= *OCS:LogPendingCount* 64)
          (member event (list "RUN_BEGIN" "RUN_RESULT" "RUN_END" "RUN_TIMING" "PHASE_TIME"
            "CALL_ERROR" "ERROR" "REPORT_ERROR" "ROLLBACK_BEGIN" "ROLLBACK_END" "RECOVERY_RESULT"
            "UNDO_BEGIN" "UNDO_END" "UNDO_UNSAFE" "UNDO_READBACK"
            "BLOCKREF_DIAG_BEGIN" "BLOCKREF_DIAG_END" "BLOCKREF_DIAG_ERROR"
            "BLOCKREF_DIAG_PROBE_BEGIN" "BLOCKREF_DIAG_PROBE" "BLOCKREF_DIAG_DXF_BEGIN" "BLOCKREF_DIAG_DXF"
            "BLOCKREF_SKIPPED")))
    (OCS:logFlush))
  nil
)

(defun OCS:trace (event data / result)
  (if *OCS:TraceActive*
    (progn
      (setq result (vl-catch-all-apply 'OCS:traceBody (list event data)))
      (if (vl-catch-all-error-p result)
        (setq *OCS:LogError* (vl-catch-all-error-message result)))))
  nil
)

(defun OCS:setStage (stage)
  (setq *OCS:Stage* stage)
  (if (not *OCS:CompactScan*) (OCS:trace "STAGE" stage))
  stage
)

(defun OCS:logStartBody ( / dirs dir stamp day path index fd result name value)
  (setq dirs (list (OCS:logVar "TEMPPREFIX") (getenv "TEMP") (OCS:logVar "DWGPREFIX")))
  (setq stamp (OCS:logVar "CDATE"))
  (setq stamp (if (numberp stamp) (rtos stamp 2 8) "unknown-date"))
  (setq day (if (= stamp "unknown-date") stamp
    (strcat (substr stamp 1 4) "-" (substr stamp 5 2) "-" (substr stamp 7 2))))
  (foreach dir dirs
    (if (and (not *OCS:LogPath*) (OCS:stringp dir) (> (strlen dir) 0))
      (progn
        (if (not (member (substr dir (strlen dir) 1) (list "/" "\\")))
          (setq dir (strcat dir "/")))
        (setq index 0 path (strcat dir "YJST-" stamp ".log"))
        ;; 不使用 mktemp：其生成的文件会在 CAD 退出时被自动删除。
        (while (findfile path)
          (setq index (1+ index) path (strcat dir "YJST-" stamp "-" (itoa index) ".log")))
        (setq *OCS:LogEncoding* "UTF-8")
        (setq fd (vl-catch-all-apply 'open (list path "w" "utf8")))
        ;; 旧 AutoLISP 不接受编码参数，沿用引擎文本编码并写入编码标记。
        (if (or (vl-catch-all-error-p fd) (not fd))
          (progn
            (setq *OCS:LogEncoding* "CAD-legacy")
            (setq fd (vl-catch-all-apply 'open (list path "w")))))
        (if (and (not (vl-catch-all-error-p fd)) fd)
          (progn
            (setq result (vl-catch-all-apply 'close (list fd)))
            (if (not (vl-catch-all-error-p result)) (setq *OCS:LogPath* path)))))))
  (if (not *OCS:LogPath*) (setq *OCS:LogError* "日志目录不可写，仅保留最近 40 条内存记录"))
  (OCS:trace "RUN_BEGIN" (list "version" *OCS:Version* "date" day "cdate" stamp "encoding" *OCS:LogEncoding*
    "diagnostics" *OCS:DiagnosticsVersion*))
  (foreach name (list "ACADVER" "PRODUCT" "PLATFORM" "LISPSYS" "DWGPREFIX" "DWGNAME"
                     "DWGTITLED" "UNDOCTL" "UNDOMARKS" "DBMOD" "CMDACTIVE" "CMDNAMES")
    (setq value (OCS:logVar name))
    (OCS:trace "ENV" (list name value)))
  (princ (if *OCS:LogPath* (strcat "\n排查日志：" *OCS:LogPath*) "\n排查日志无法落盘，运行后输入 YJSTLOG 查看记录。"))
)

(defun OCS:logStart ( / result)
  (setq *OCS:LogPath* nil *OCS:LogError* nil *OCS:LogEncoding* nil
        *OCS:LogTail* nil *OCS:LogSeq* 0 *OCS:TraceActive* T *OCS:Stage* "初始化日志"
        *OCS:LogPending* nil *OCS:LogPendingCount* 0)
  (setq result (vl-catch-all-apply 'OCS:logStartBody nil))
  (if (vl-catch-all-error-p result)
    (progn
      (setq *OCS:LogError* (vl-catch-all-error-message result))
      (princ "\n日志初始化失败，运行后输入 YJSTLOG 查看记录。")))
  nil
)

(defun c:YJSTLOG ( / line)
  (if (and *OCS:UndoDiagActive* (not *OCS:Running*))
    (OCS:undoDiagSafe 'OCS:undoDiagFinish nil))
  (if *OCS:LogPath* (princ (strcat "\n最近一次排查日志：" *OCS:LogPath*))
    (princ "\n最近一次运行没有可用日志文件。"))
  (if (and *OCS:UndoDiagLog* (not (equal *OCS:UndoDiagLog* *OCS:LogPath*)))
    (princ (strcat "\n本次撤销诊断日志：" *OCS:UndoDiagLog*)))
  (if *OCS:UndoDiagError*
    (progn
      (princ (strcat "\n撤销诊断提示：" *OCS:UndoDiagError*))
      (foreach line *OCS:UndoDiagTail* (princ (strcat "\n" line)))))
  (if *OCS:LogError*
    (progn
      (princ (strcat "\n日志写入异常：" *OCS:LogError* "；以下为最近 40 条内存记录："))
      (foreach line *OCS:LogTail* (princ (strcat "\n" line)))))
  (princ)
)

;; 调用参数只记录短标量和类型，避免把长篇图纸正文或 COM 对象展开到日志。
(defun OCS:logArgs (args / out value)
  (setq out nil)
  (foreach value args
    (setq out (cons
      (cond ((OCS:stringp value)
             (if (> (strlen value) 160) (strcat "<text-length=" (itoa (strlen value)) ">") value))
            ((or (numberp value) (null value) (equal (type value) 'SYM)) value)
            (T (strcat "<" (vl-symbol-name (type value)) ">"))) out)))
  (reverse out)
)

(defun OCS:tracedCall (fn args / result detail quiet name)
  (setq name (strcase (vl-symbol-name fn)))
  (setq quiet (and *OCS:CompactScan*
    (or (= (substr name 1 8) "VLA-GET-")
        (member name '("VLA-ITEM" "VLA-GETFONT" "HANDENT" "ENTGET" "VLA-FIELDCODE"
          "VLA-GETATTRIBUTES" "VLA-GETCONSTANTATTRIBUTES" "VLAX-VARIANT-VALUE"
          "VLAX-SAFEARRAY-GET-DIM" "VLAX-SAFEARRAY-GET-L-BOUND"
          "VLAX-SAFEARRAY-GET-U-BOUND" "VLAX-SAFEARRAY->LIST")))))
  (if quiet (setq *OCS:CompactReadCount* (1+ *OCS:CompactReadCount*)))
  (if (and *OCS:TraceActive* (not quiet))
    (progn
      (setq detail (vl-catch-all-apply 'OCS:logArgs (list args)))
      (if (vl-catch-all-error-p detail) (setq detail "<参数摘要不可用>"))
      (OCS:trace "CALL_BEGIN" (list (vl-symbol-name fn) detail))
      ;; 写入接口前保存调用上下文；普通读取批量落盘。
      (if (not (or (= (substr (strcase (vl-symbol-name fn)) 1 8) "VLA-GET-")
                   (member (strcase (vl-symbol-name fn)) (list "VLA-ITEM" "VLA-GETFONT"))
                   (and (equal *OCS:ConversionMode* 'fast)
                        (member (strcase (vl-symbol-name fn)) '("HANDENT" "ENTGET")))))
        (OCS:logFlush))))
  (setq result (vl-catch-all-apply fn args))
  (if (vl-catch-all-error-p result)
    (progn
      (if quiet (OCS:trace "READ_ERROR_CONTEXT" (list name (OCS:logArgs args))))
      (OCS:trace "CALL_ERROR" (list (vl-symbol-name fn) (vl-catch-all-error-message result))))
    (if (not quiet) (OCS:trace "CALL_OK" (vl-symbol-name fn))))
  result
)

;;; =====================================================================
;;; 日期：2026-10-17。撤销事件诊断：只读采样、独立追加日志，回调内不执行 CAD 命令。
;;; 不改变字体、撤销设置、分组或用户历史；最多监听 40 个后续命令。
;;; =====================================================================
(defun OCS:undoDiagContext ( / name out)
  (foreach name '("DWGPREFIX" "DWGNAME" "UNDOCTL" "UNDOMARKS" "DBMOD" "CMDACTIVE" "CMDNAMES")
    (setq out (append out (list name (OCS:logVar name)))))
  (append out (list "running" *OCS:Running* "undoMark" *OCS:UndoMark*
    "wrote" *OCS:Wrote* "command" *OCS:UndoDiagCurrentCommand*))
)

(defun OCS:undoDiagEmitBody (event data / line *OCS:LogPath* *OCS:LogEncoding*)
  (setq *OCS:LogPath* *OCS:UndoDiagLog* *OCS:LogEncoding* *OCS:UndoDiagEncoding*
        *OCS:UndoDiagSeq* (1+ *OCS:UndoDiagSeq*))
  (setq line (vl-prin1-to-string (list (strcat "D" (itoa *OCS:UndoDiagSeq*))
    (OCS:logVar "MILLISECS") event "撤销事件诊断" data)))
  (setq *OCS:UndoDiagTail* (append *OCS:UndoDiagTail* (list line)))
  (if (> (length *OCS:UndoDiagTail*) 40) (setq *OCS:UndoDiagTail* (cdr *OCS:UndoDiagTail*)))
  (if *OCS:LogPath* (OCS:logWriteLines (list line)) "撤销诊断没有可写日志路径")
)

(defun OCS:undoDiagEmit (event data / r)
  (setq r (vl-catch-all-apply 'OCS:undoDiagEmitBody (list event data)))
  (cond ((vl-catch-all-error-p r) (setq *OCS:UndoDiagError* (vl-catch-all-error-message r)))
        ((OCS:stringp r) (setq *OCS:UndoDiagError* r)))
  nil
)

(defun OCS:undoDiagSafe (fn args / r)
  (setq r (vl-catch-all-apply fn args))
  (if (vl-catch-all-error-p r)
    (progn
      (setq *OCS:UndoDiagError* (vl-catch-all-error-message r))
      (OCS:undoDiagEmit "UNDO_DIAG_ERROR" (list (vl-symbol-name fn) *OCS:UndoDiagError*))))
  nil
)

(defun OCS:undoDiagRead (handle / ent data out pair count)
  (setq ent (handent handle) count 0)
  (if ent (setq data (entget ent '("ACAD"))))
  (foreach pair data
    (if (and (< count 128)
         (member (car pair) '(-3 0 1 2 3 4 5 7 8 10 11 40 41 50 70 71 90 280 281 300 301 302 303 304 330 344 360)))
      (setq out (cons pair out) count (1+ count))))
  (list "readable" (not (null data)) "dxfPairs" (length data)
        "samplePairs" (reverse out) "sampleLimit" 128)
)

(defun OCS:undoDiagPreview (state / out pair value)
  (foreach pair (OCS:assocd "samplePairs" state nil)
    (setq value (cdr pair))
    (if (and (OCS:stringp value) (> (strlen value) 240))
      (setq value (list "length" (strlen value) "prefix" (substr value 1 160)
                       "suffix" (substr value (- (strlen value) 39)))))
    (setq out (cons (cons (car pair) value) out)))
  (list "readable" (OCS:assocd "readable" state nil) "dxfPairs" (OCS:assocd "dxfPairs" state 0)
        "samplePairs" (reverse out) "sampleLimit" 128)
)

(defun OCS:undoDiagAddSample (kind ent / data handle)
  (if ent (setq data (entget ent) handle (OCS:assocd 5 data nil)))
  (if (and handle (not (OCS:undoDiagFindSample handle)))
    (setq *OCS:UndoDiagSamples* (cons (list "kind" kind "handle" handle
      "before" (OCS:undoDiagRead handle)) *OCS:UndoDiagSamples*)))
)

(defun OCS:undoDiagFindSample (handle / item found)
  (foreach item *OCS:UndoDiagSamples*
    (if (equal handle (OCS:assocd "handle" item nil)) (setq found item)))
  found
)

(defun OCS:undoDiagSnapshot (phase / item handle current before after beforeOk afterOk)
  (OCS:undoDiagEmit "UNDO_DIAG_STATE" (list "phase" phase "context" (OCS:undoDiagContext)
    "writes" *OCS:UndoDiagWrites* "dbEvents" *OCS:UndoDiagDbEvents*))
  (foreach item *OCS:UndoDiagSamples*
    (setq handle (OCS:assocd "handle" item "")
          current (vl-catch-all-apply 'OCS:undoDiagRead (list handle)))
    (if (vl-catch-all-error-p current)
      (OCS:undoDiagEmit "UNDO_DIAG_OBJECT_ERROR" (list handle (vl-catch-all-error-message current)))
      (progn
        (setq before (OCS:assocd "before" item nil) after (OCS:assocd "converted" item nil)
              beforeOk (equal before current) afterOk (and after (equal after current)))
        (OCS:undoDiagEmit "UNDO_DIAG_OBJECT" (list "phase" phase "kind" (OCS:assocd "kind" item "")
          "handle" handle "matchesBeforeSample" beforeOk "matchesConvertedSample" afterOk
          "current" (OCS:undoDiagPreview current))))))
)

(defun OCS:undoDiagReadStyleFont (handle phase / ent)
  (setq ent (handent handle))
  (if ent (OCS:fontState (vlax-ename->vla-object ent) phase) (list "missing" T))
)

(defun OCS:undoDiagStyleFonts (phase / item r)
  ;; 只在显式命令内读字体及 DXF；事件回调不调用 entget。
  (foreach item *OCS:UndoDiagSamples*
    (if (= (OCS:assocd "kind" item "") "style")
      (progn
        (setq r (vl-catch-all-apply 'OCS:undoDiagReadStyleFont
          (list (OCS:assocd "handle" item "") phase)))
        (OCS:undoDiagEmit "UNDO_DIAG_FONT" (list "phase" phase "handle" (OCS:assocd "handle" item "")
          "state" (if (vl-catch-all-error-p r) nil r)
          "error" (if (vl-catch-all-error-p r) (vl-catch-all-error-message r) nil))))))
)

(defun OCS:undoDiagAttach (fn callbacks / r)
  (setq r (vl-catch-all-apply fn (list "YJST undo diagnostics" callbacks)))
  (if (or (vl-catch-all-error-p r) (not r))
    (OCS:undoDiagEmit "UNDO_DIAG_ATTACH" (list "type" (vl-symbol-name fn) "ok" nil
      "error" (if (vl-catch-all-error-p r) (vl-catch-all-error-message r) "reactor returned nil")))
    (progn
      (setq *OCS:UndoDiagReactors* (cons r *OCS:UndoDiagReactors*))
      (OCS:undoDiagEmit "UNDO_DIAG_ATTACH" (list "type" (vl-symbol-name fn) "ok" T))))
)

(defun OCS:undoDiagBegin ( / item n)
  (setq *OCS:UndoDiagLog* *OCS:LogPath* *OCS:UndoDiagEncoding* *OCS:LogEncoding*
        *OCS:UndoDiagError* nil *OCS:UndoDiagTail* nil *OCS:UndoDiagSamples* nil *OCS:UndoDiagSeq* 0
        *OCS:UndoDiagCommands* 0 *OCS:UndoDiagWrites* 0 *OCS:UndoDiagDbEvents* 0
        *OCS:UndoDiagDbLogged* 0 *OCS:UndoDiagCurrentCommand* ""
        *OCS:UndoDiagDoc* (list (OCS:logVar "DWGPREFIX") (OCS:logVar "DWGNAME")))
  (OCS:undoDiagEmit "UNDO_DIAG_BEGIN" (list "version" *OCS:Version* "diagnostics" *OCS:DiagnosticsVersion*
    "context" (OCS:undoDiagContext)))
  (OCS:undoDiagSafe 'OCS:undoDiagAddSample (list "previous-last-entity" (entlast)))
  (setq n 0)
  (foreach item (OCS:assocd "styles" *OCS:Plan* nil)
    (if (< n 8) (progn (OCS:undoDiagAddSample "style" (tblobjname "STYLE" (OCS:assocd "name" item ""))) (setq n (1+ n)))))
  (setq n 0)
  (foreach item (OCS:assocd "targets" *OCS:Plan* nil)
    (if (< n 8) (progn (OCS:undoDiagAddSample "text-host" (vlax-vla-object->ename (OCS:assocd "obj" item nil))) (setq n (1+ n)))))
  (setq n 0)
  (foreach item (OCS:assocd "fieldEdits" *OCS:Plan* nil)
    (if (< n 4) (progn (OCS:undoDiagAddSample "field" (OCS:assocd "ent" item nil)) (setq n (1+ n)))))
  (setq *OCS:UndoDiagSamples* (reverse *OCS:UndoDiagSamples*) *OCS:UndoDiagActive* T)
  (OCS:undoDiagAttach 'vlr-command-reactor '((:vlr-commandWillStart . OCS:undoDiagCommandStart)
    (:vlr-commandEnded . OCS:undoDiagCommandEnd) (:vlr-commandCancelled . OCS:undoDiagCommandCancel)
    (:vlr-commandFailed . OCS:undoDiagCommandFail)))
  (OCS:undoDiagAttach 'vlr-undo-reactor '((:vlr-undoSubcommandAuto . OCS:undoDiagUndo)
    (:vlr-undoSubcommandControl . OCS:undoDiagUndo) (:vlr-undoSubcommandBegin . OCS:undoDiagUndo)
    (:vlr-undoSubcommandEnd . OCS:undoDiagUndo) (:vlr-undoSubcommandMark . OCS:undoDiagUndo)
    (:vlr-undoSubcommandBack . OCS:undoDiagUndo) (:vlr-undoSubcommandNumber . OCS:undoDiagUndo)))
  (OCS:undoDiagAttach 'vlr-acdb-reactor '((:vlr-objectModified . OCS:undoDiagDbModified)
    (:vlr-objectUnAppended . OCS:undoDiagDbUnappended) (:vlr-objectErased . OCS:undoDiagDbErased)
    (:vlr-objectReAppended . OCS:undoDiagDbReappended)))
  (OCS:undoDiagAttach 'vlr-dwg-reactor '((:vlr-beginClose . OCS:undoDiagClose)))
  (OCS:undoDiagSnapshot "BEFORE_CONVERT")
  (OCS:undoDiagStyleFonts "BEFORE_CONVERT")
)

(defun OCS:undoDiagConverted (report / item current out)
  (if *OCS:UndoDiagActive*
    (progn
      (foreach item *OCS:UndoDiagSamples*
        (setq current (vl-catch-all-apply 'OCS:undoDiagRead (list (OCS:assocd "handle" item ""))))
        (if (not (vl-catch-all-error-p current)) (setq item (OCS:putPair item "converted" current)))
        (setq out (cons item out)))
      (setq *OCS:UndoDiagSamples* (reverse out) *OCS:UndoDiagDbLogged* 0)
      (OCS:undoDiagEmit "UNDO_DIAG_CONVERTED" (list "status" (OCS:assocd "status" report "?")
        "writes" *OCS:UndoDiagWrites* "logPath" *OCS:UndoDiagLog*))
      (OCS:undoDiagSnapshot "AFTER_CONVERT")
      (OCS:undoDiagStyleFonts "AFTER_CONVERT")
      (princ "\n撤销诊断已记录：请按一次 Ctrl+Z，再输入 YJSTLOG，随后提供该日志。")))
)

(defun OCS:undoDiagWrite (fn args result / first ent data name)
  (setq *OCS:UndoDiagWrites* (1+ *OCS:UndoDiagWrites*))
  (if (<= *OCS:UndoDiagWrites* 32)
    (progn
      (setq first (car args))
      (if (member fn '(entmod entmake))
        (setq data first name (OCS:assocd 2 first nil))
        (progn
          (setq ent (vl-catch-all-apply 'vlax-vla-object->ename (list first)))
          (if (not (vl-catch-all-error-p ent)) (setq data (vl-catch-all-apply 'entget (list ent))))
          (if (vl-catch-all-error-p data) (setq data nil))))
      (OCS:undoDiagEmit "UNDO_DIAG_WRITE" (list "number" *OCS:UndoDiagWrites* "function" (vl-symbol-name fn)
        "handle" (OCS:assocd 5 data nil) "name" name
        "error" (if (vl-catch-all-error-p result) (vl-catch-all-error-message result) nil)
        "returnedNil" (null result) "context" (OCS:undoDiagContext)))))
)

(defun OCS:undoDiagCommandName (data / name)
  (setq name (if (OCS:stringp (car data)) (strcase (car data)) ""))
  (while (and (> (strlen name) 0) (member (substr name 1 1) '("_" "." "'")))
    (setq name (substr name 2)))
  name
)

(defun OCS:undoDiagEventBody (event data / name obj kind handle sample)
  (cond
    ((member event '("COMMAND_START" "COMMAND_END" "COMMAND_CANCEL" "COMMAND_FAIL"))
      (setq name (OCS:undoDiagCommandName data))
      (if (= event "COMMAND_START")
        (progn (setq *OCS:UndoDiagCurrentCommand* name)
          (if (not *OCS:Running*)
            (progn
              (setq *OCS:UndoDiagCommands* (1+ *OCS:UndoDiagCommands*))
              (if (member name '("U" "UNDO" "REDO" "MREDO")) (setq *OCS:UndoDiagDbLogged* 0))))))
      (OCS:undoDiagEmit "UNDO_DIAG_COMMAND" (list "event" event "name" name "raw" data
        "context" (OCS:undoDiagContext)))
      (if (member name '("U" "UNDO" "REDO" "MREDO"))
        (OCS:undoDiagEmit "UNDO_DIAG_READ_DEFERRED" (list "phase" (strcat event ":" name)
          "readAt" "YJSTLOG")))
      (if (and (not *OCS:Running*) (>= *OCS:UndoDiagCommands* 40))
        (OCS:undoDiagStop "command-limit")))
    ((= event "UNDO_SUBCOMMAND")
      (OCS:undoDiagEmit "UNDO_DIAG_SUBCOMMAND" (list "data" data "context" (OCS:undoDiagContext))))
    (T
      (setq *OCS:UndoDiagDbEvents* (1+ *OCS:UndoDiagDbEvents*))
      (if (< *OCS:UndoDiagDbLogged* 64)
        (progn
          ;; 原生数据库回调第二参是对象列表；保留直接对象的兼容分支。
          (setq obj (if (OCS:consp data) (car data) data)
                handle (vl-catch-all-apply 'vla-get-Handle (list obj))
                kind (vl-catch-all-apply 'vla-get-ObjectName (list obj)))
          (if (vl-catch-all-error-p handle) (setq handle nil))
          (if (vl-catch-all-error-p kind) (setq kind nil))
          (setq sample (OCS:undoDiagFindSample handle))
          (setq *OCS:UndoDiagDbLogged* (1+ *OCS:UndoDiagDbLogged*))
          (OCS:undoDiagEmit "UNDO_DIAG_DB_EVENT" (list "event" event "handle" handle
            "type" kind "sampleKind" (OCS:assocd "kind" sample nil)
            "context" (OCS:undoDiagContext)))))))
)

(defun OCS:undoDiagCallback (event data / r)
  (if (and *OCS:UndoDiagActive* (not *OCS:UndoDiagBusy*))
    (progn
      (setq *OCS:UndoDiagBusy* T)
      (if (equal *OCS:UndoDiagDoc* (list (OCS:logVar "DWGPREFIX") (OCS:logVar "DWGNAME")))
        (setq r (vl-catch-all-apply 'OCS:undoDiagEventBody (list event data)))
        (progn
          (OCS:undoDiagEmit "UNDO_DIAG_DOCUMENT_CHANGED" (OCS:undoDiagContext))
          (setq r (vl-catch-all-apply 'OCS:undoDiagStop (list "document-changed")))))
      (if (vl-catch-all-error-p r)
        (OCS:undoDiagEmit "UNDO_DIAG_CALLBACK_ERROR" (list event (vl-catch-all-error-message r))))
      (setq *OCS:UndoDiagBusy* nil)))
  nil
)

(defun OCS:undoDiagCommandStart (reactor data) (OCS:undoDiagCallback "COMMAND_START" data))
(defun OCS:undoDiagCommandEnd (reactor data) (OCS:undoDiagCallback "COMMAND_END" data))
(defun OCS:undoDiagCommandCancel (reactor data) (OCS:undoDiagCallback "COMMAND_CANCEL" data))
(defun OCS:undoDiagCommandFail (reactor data) (OCS:undoDiagCallback "COMMAND_FAIL" data))
(defun OCS:undoDiagDbModified (reactor obj) (OCS:undoDiagCallback "DB_MODIFIED" obj))
(defun OCS:undoDiagDbUnappended (reactor obj) (OCS:undoDiagCallback "DB_UNAPPENDED" obj))
(defun OCS:undoDiagDbErased (reactor obj) (OCS:undoDiagCallback "DB_ERASED" obj))
(defun OCS:undoDiagDbReappended (reactor obj) (OCS:undoDiagCallback "DB_REAPPENDED" obj))
(defun OCS:undoDiagUndo (reactor data / reaction)
  (setq reaction (vl-catch-all-apply 'vlr-current-reaction-name nil))
  (OCS:undoDiagCallback "UNDO_SUBCOMMAND" (list (if (vl-catch-all-error-p reaction) nil reaction) data))
)
(defun OCS:undoDiagClose (reactor data) (OCS:undoDiagSafe 'OCS:undoDiagStop (list "drawing-close")))

(defun OCS:undoDiagStop (reason / reactor r pending)
  (setq *OCS:UndoDiagActive* nil)
  (foreach reactor *OCS:UndoDiagReactors*
    (setq r (vl-catch-all-apply 'vlr-remove (list reactor)))
    (if (vl-catch-all-error-p r) (setq pending (cons reactor pending))))
  (setq *OCS:UndoDiagReactors* (reverse pending))
  (OCS:undoDiagEmit "UNDO_DIAG_STOP" (list "reason" reason "pendingReactors" (length pending)
    "commands" *OCS:UndoDiagCommands* "writes" *OCS:UndoDiagWrites* "dbEvents" *OCS:UndoDiagDbEvents*))
)

(defun OCS:undoDiagFinish ()
  (if (equal *OCS:UndoDiagDoc* (list (OCS:logVar "DWGPREFIX") (OCS:logVar "DWGNAME")))
    (progn
      (OCS:undoDiagSafe 'OCS:undoDiagSnapshot (list "LOG_REQUEST"))
      (OCS:undoDiagSafe 'OCS:undoDiagStyleFonts (list "LOG_REQUEST")))
    (OCS:undoDiagEmit "UNDO_DIAG_DOCUMENT_CHANGED" (OCS:undoDiagContext)))
  (OCS:undoDiagStop "log-request")
)

;;; =====================================================================
;;; 日期：2026-10-17。相关对象撤销/重做后，仅在命令结束通知中再生全部视口。
;;; 对象回调只置标志；不发 CAD 命令、不改变字体、不创建撤销分组。
;;; =====================================================================
(defun OCS:refreshEmitBody (event data / *OCS:LogPath* *OCS:LogEncoding*)
  (setq *OCS:LogPath* *OCS:RefreshLog* *OCS:LogEncoding* *OCS:RefreshEncoding*
        *OCS:RefreshSeq* (1+ *OCS:RefreshSeq*))
  (if *OCS:LogPath*
    (OCS:logWriteLines (list (vl-prin1-to-string
      (list (strcat "R" (itoa *OCS:RefreshSeq*)) (OCS:logVar "MILLISECS")
        event "撤销后显示刷新" data)))))
)

(defun OCS:refreshEmit (event data)
  (vl-catch-all-apply 'OCS:refreshEmitBody (list event data))
  nil
)

(defun OCS:refreshStop (reason / reactor)
  (setq *OCS:RefreshActive* nil *OCS:RefreshDirty* nil *OCS:RefreshCommand* nil)
  (foreach reactor *OCS:RefreshReactors*
    (vl-catch-all-apply 'vlr-remove (list reactor)))
  (setq *OCS:RefreshReactors* nil *OCS:RefreshDoc* nil)
  (OCS:refreshEmit "UNDO_REFRESH_STOP" (list "reason" reason))
)

(defun OCS:refreshAddOwner (obj owners)
  (if (and obj (not (member obj owners))) (cons obj owners) owners)
)

(defun OCS:refreshOwners ( / owners item ent obj)
  ;; 在显式转换命令内取得对象，回调阶段不再调用实体读取接口。
  (foreach item (OCS:assocd "styles" *OCS:Plan* nil)
    (setq ent (tblobjname "STYLE" (OCS:assocd "name" item "")))
    (if ent (setq owners (OCS:refreshAddOwner (vlax-ename->vla-object ent) owners))))
  (foreach item (OCS:assocd "targets" *OCS:Plan* nil)
    (setq owners (OCS:refreshAddOwner (OCS:assocd "obj" item nil) owners)))
  (foreach item (OCS:assocd "fieldEdits" *OCS:Plan* nil)
    (setq ent (OCS:assocd "ent" item nil))
    (if ent
      (progn
        (setq obj (vl-catch-all-apply 'vlax-ename->vla-object (list ent)))
        (if (not (vl-catch-all-error-p obj)) (setq owners (OCS:refreshAddOwner obj owners)))))
    (setq owners (OCS:refreshAddOwner (OCS:assocd "table" item nil) owners)))
  owners
)

(defun OCS:refreshAttach (fn args / reactor)
  (setq reactor (vl-catch-all-apply fn args))
  (if (vl-catch-all-error-p reactor)
    (OCS:fail (vl-catch-all-error-message reactor)))
  (if (not reactor) (OCS:fail "显示刷新反应器创建返回空值"))
  (setq *OCS:RefreshReactors* (cons reactor *OCS:RefreshReactors*))
)

(defun OCS:refreshInstall ( / owners)
  (if (or *OCS:RefreshActive* *OCS:RefreshReactors*) (OCS:refreshStop "replace-watch"))
  (setq *OCS:RefreshLog* *OCS:LogPath* *OCS:RefreshEncoding* *OCS:LogEncoding*
        *OCS:RefreshSeq* 0 *OCS:RefreshError* nil *OCS:RefreshDoc* (OCS:activeDoc)
        owners (OCS:refreshOwners))
  (if owners
    (progn
      (OCS:refreshAttach 'vlr-object-reactor (list owners "YJST undo display refresh"
        '((:vlr-modifyUndone . OCS:refreshObjectChanged) (:vlr-modified . OCS:refreshObjectChanged)
          (:vlr-modifiedXData . OCS:refreshObjectChanged) (:vlr-erased . OCS:refreshObjectChanged)
          (:vlr-unerased . OCS:refreshObjectChanged) (:vlr-unappended . OCS:refreshObjectChanged)
          (:vlr-reappended . OCS:refreshObjectChanged))))
      (OCS:refreshAttach 'vlr-command-reactor (list "YJST undo display refresh"
        '((:vlr-commandWillStart . OCS:refreshCommandStart) (:vlr-commandEnded . OCS:refreshCommandEnd)
          (:vlr-commandCancelled . OCS:refreshCommandEnd) (:vlr-commandFailed . OCS:refreshCommandEnd))))
      (OCS:refreshAttach 'vlr-dwg-reactor (list "YJST undo display refresh"
        '((:vlr-beginClose . OCS:refreshClose))))
      (setq *OCS:RefreshActive* T)
      (OCS:refreshEmit "UNDO_REFRESH_WATCH" (list "objects" (length owners) "viewports" "all"))))
)

(defun OCS:refreshWatch (report / r *OCS:FailureMessage*)
  (if (and (member (OCS:assocd "status" report "") '("已完成" "部分完成" "无需修改"))
           (= (OCS:assocd "recoverFailed" report 0) 0)
           (or (= (OCS:assocd "errors" report 0) 0) (OCS:assocd "isolationVerified" report nil)))
    (progn
      ;; 无需修改的再次运行保留已有监视；重载后可从当前计划重新建立。
      (if (or (not *OCS:RefreshActive*)
              (> (+ (OCS:assocd "stylesModified" report 0) (OCS:assocd "fontRunsChanged" report 0)) 0))
        (progn
          (setq r (vl-catch-all-apply 'OCS:refreshInstall nil))
          (if (vl-catch-all-error-p r)
            (progn
              (setq *OCS:RefreshError* (vl-catch-all-error-message r))
              (OCS:refreshStop "attach-failed")
              (OCS:refreshEmit "UNDO_REFRESH_ERROR" (list "phase" "attach" "error" *OCS:RefreshError*))
              (princ "\n撤销后自动显示刷新不可用；若画面滞后，请输入 REGENALL。")))))))
)

(defun OCS:refreshObjectChanged (owner reactor data)
  (if (and *OCS:RefreshActive* *OCS:RefreshCommand* (not *OCS:RefreshBusy*) (not *OCS:Running*))
    (setq *OCS:RefreshDirty* T))
  (princ)
)

(defun OCS:refreshCommandStart (reactor data / name doc)
  (if (and *OCS:RefreshActive* (not *OCS:RefreshBusy*) (not *OCS:Running*))
    (progn
      (setq name (OCS:undoDiagCommandName data)
            doc (vl-catch-all-apply 'OCS:activeDoc nil))
      (if (and (not (vl-catch-all-error-p doc)) (equal doc *OCS:RefreshDoc*)
               (member name '("U" "UNDO" "REDO" "MREDO")))
        (setq *OCS:RefreshCommand* name *OCS:RefreshDirty* nil))))
  (princ)
)

(defun OCS:refreshCommandEnd (reactor data / name dirty doc r)
  (if (and *OCS:RefreshActive* *OCS:RefreshCommand* (not *OCS:RefreshBusy*) (not *OCS:Running*))
    (progn
      (setq name (OCS:undoDiagCommandName data))
      (if (= name *OCS:RefreshCommand*)
        (progn
          (setq dirty *OCS:RefreshDirty* *OCS:RefreshDirty* nil *OCS:RefreshCommand* nil
                doc (vl-catch-all-apply 'OCS:activeDoc nil))
          (if (and dirty (not (vl-catch-all-error-p doc)) (equal doc *OCS:RefreshDoc*))
            (progn
              (setq *OCS:RefreshBusy* T)
              (setq r (vl-catch-all-apply 'vla-Regen (list doc 1))) ; acAllViewports
              (OCS:refreshEmit "UNDO_REFRESH" (list "command" name "ok" (not (vl-catch-all-error-p r))
                "error" (if (vl-catch-all-error-p r) (vl-catch-all-error-message r) nil)))
              (if (vl-catch-all-error-p r)
                (progn
                  (setq *OCS:RefreshError* (vl-catch-all-error-message r))
                  (princ "\n撤销后自动显示刷新失败，请输入 REGENALL，并提供 YJSTLOG 日志。")))
              (setq *OCS:RefreshBusy* nil)))))))
  (princ)
)

(defun OCS:refreshClose (reactor data)
  (OCS:refreshStop "drawing-close")
  (princ)
)

;;; ------------------------- 小工具 -------------------------

;; 字符串包含
(defun OCS:strContains (s sub / ls lsub i result)
  (setq ls (strlen s) lsub (strlen sub))
  (if (or (= lsub 0) (< ls lsub))
    (= s sub)
    (progn
      (setq i 1 result nil)
      (while (and (<= i (1+ (- ls lsub))) (not result))
        (if (= (substr s i lsub) sub) (setq result T))
        (setq i (1+ i))
      )
      result
    )
  )
)

;; 字符串中第 n 次出现 sub 的起始位置，找不到返回 nil
(defun OCS:strFindNth (s sub n / ls lsub i c)
  (setq ls (strlen s) lsub (strlen sub) i 1 c 0)
  (if (= lsub 0) nil
    (progn
      (while (and (<= i (1+ (- ls lsub))) (< c n))
        (if (= (substr s i lsub) sub) (setq c (1+ c)))
        (if (< c n) (setq i (1+ i)))
      )
      (if (= c n) i nil)
    )
  )
)

;; 是否为十六进制字符
(defun OCS:isHexChar (ch)
  (and (= (strlen ch) 1)
       (or (and (>= ch "0") (<= ch "9"))
           (and (>= ch "a") (<= ch "f"))
           (and (>= ch "A") (<= ch "F"))))
)

;; 键入十进制整数 → 十六进制字符串（用于 1071 打包）
(defun OCS:toHex (n / digits map out q r)
  (setq digits "0123456789ABCDEF" out "")
  (if (< n 0) (setq n (+ n 4294967296)))  ; 有符号 → 无符号 32 位
  (if (= n 0) "0"
    (progn
      (while (> n 0)
        (setq q (fix (/ n 16)) r (- n (* q 16)))
        (setq out (strcat (substr digits (1+ r) 1) out))
        (setq n q)
      )
      out
    )
  )
)

;; 十六进制字符串 → 整数
(defun OCS:fromHex (s / digits n i p)
  (setq digits "0123456789ABCDEF" n 0 i 1)
  (while (<= i (strlen s))
    (setq p (vl-position (substr s i 1) (OCS:splitChars digits)))
    (if p (setq n (+ (* n 16) p)))
    (setq i (1+ i))
  )
  n
)

(defun OCS:splitChars (s / out i)
  (setq out nil i 1)
  (while (<= i (strlen s))
    (setq out (append out (list (substr s i 1))))
    (setq i (1+ i))
  )
  out
)

;; 打包 1071：低 8 位 charset，位 8 bold，位 9 italic，
;; 位 16-23 pitch/family（参考 DXF 1071 与 SetFont 参数）
(defun OCS:pack1071 (charSet bold italic pitchFamily / v)
  (setq v (logand charSet 255))
  (if bold   (setq v (logior v 256)))
  (if italic (setq v (logior v 512)))
  (setq v (logior v (lsh (logand pitchFamily 255) 16)))
  v
)

(defun OCS:unpack1071 (v / charSet bold italic pf)
  (setq charSet (logand v 255)
        bold    (/= 0 (logand v 256))
        italic  (/= 0 (logand v 512))
        pf      (logand (lsh v -16) 255))
  (list charSet bold italic pf)
)

;; 关联列表取值（无则默认）
(defun OCS:assocd (key lst default / pair found value)
  ;; 数字键只用于 DXF 点对；业务数据使用字符串键的扁平 plist。
  (if (numberp key)
    (if (setq pair (assoc key lst)) (cdr pair) default)
    (progn
      (setq found nil value default)
      (while (and lst (not found))
        (if (OCS:consp (car lst))
          (setq lst (cdr lst)) ; 跳过 problem 三元组
          (progn
            (if (and (equal (car lst) key) (cdr lst))
              (setq found T value (cadr lst)))
            (setq lst (cdr (cdr lst)))
          )
        )
      )
      value
    )
  )
)

;; 注意：不使用 defmacro / 反引号宏。部分 CAD 引擎不把 defmacro 当特殊形式，
;; 加载时会把 (fn &rest args) 参数表当普通调用求值，报 "no function definition: FN"。
;; 报错包装直接用 vl-catch-all-apply（见各调用点），此处只保留 errp/errmsg。

;; 报错判断
(defun OCS:errp (x)
  (and (OCS:consp x) (equal (car x) "error"))
)

;; 错误信息取文本
(defun OCS:errmsg (x)
  (if (OCS:errp x) (cdr x) "")
)

;;; =====================================================================
;;; 纯函数：字体格式扫描器 OCS:NormalizeFontRuns
;;; （方案第 5 节；不访问任何 CAD 对象）
;;; =====================================================================

;; 内部状态 plist：(:i 位置 :issues 问题列表 :changes 修改计数)
;; 返回新 plist。

;; 读取字段范围 %< ... >%（支持转义与嵌套 %< >%），返回 (新位置 结束位置)
;; 若字段未闭合，记录 UNTERMINATED_FIELD 并把位置推到串尾。
(defun OCS:scanField (s i len st / depth c j closed)
  (setq j (+ i 2) depth 1 closed nil)
  (while (and (<= j len) (not closed))
    (setq c (substr s j 1))
    (cond
      ((= c "\\")
       (setq j (+ j 2)))
      ((and (= c "%") (< j len) (= (substr s (1+ j) 1) "<"))
       (setq depth (1+ depth) j (+ j 2)))
      ((and (= c ">") (< j len) (= (substr s (1+ j) 1) "%"))
       (setq depth (1- depth) j (+ j 2))
       (if (<= depth 0) (setq closed T)))
      ((= c ">") (setq j (1+ j)))
      (T (setq j (1+ j)))
    )
  )
  (if (not closed)
    (progn
      (setq st (OCS:addIssue st "UNTERMINATED_FIELD" i "字段 %<...>% 未闭合"))
      (setq j (1+ len))
    )
  )
  (list (1- j) j)  ; 返回 (字段结束位置(含) 下一扫描位置)
)

;; 读取字体描述至 ;（识别转义与嵌套花括号），返回 (描述 结束后位置 err)
(defun OCS:readFontDesc (s i len / j c depth buf err closed)
  (setq j i depth 0 buf "" err nil closed nil)
  (while (and (<= j len) (not err) (not closed))
    (setq c (substr s j 1))
    (cond
      ((= c "\\")
       (if (< j len)
         (progn (setq buf (strcat buf c (substr s (1+ j) 1))) (setq j (+ j 2)))
         (progn (setq err "字体描述以孤立反斜杠结尾") (setq j (1+ j)))
       ))
      ((= c "{") (setq depth (1+ depth) buf (strcat buf c) j (1+ j)))
      ((= c "}")
       (if (> depth 0)
         (progn (setq depth (1- depth) buf (strcat buf c) j (1+ j)))
         (progn (setq err "字体描述中出现多余的 }") (setq j (1+ j)))
       ))
      ((= c ";")
       (if (= depth 0)
         (setq closed T j (1+ j))              ; 遇到分号立即结束
         (progn (setq buf (strcat buf c) j (1+ j)))
       ))
      (T (setq buf (strcat buf c) j (1+ j)))
    )
  )
  (if (and (not err) (> depth 0))
    (setq err "字体描述中花括号未闭合")
  )
  (if (and (not err) (not closed))
    ;; 循环退出但没遇到 ';'：说明串已耗尽
    (setq err "字体指令不完整（缺少分号）")
  )
  (list buf (1- j) err)
)

(defun OCS:chompDesc (s)
  ;; 去掉尾部空白
  (while (and (> (strlen s) 0)
              (OCS:isSpaceChar (substr s (strlen s) 1)))
    (setq s (substr s 1 (1- (strlen s))))
  )
  s
)

(defun OCS:isSpaceChar (c)
  (or (= c " ") (= c "\t") (= c "\n") (= c "\r"))
)

(defun OCS:strEndsWithChar (s c)
  (and (> (strlen s) 0) (= (substr s (strlen s) 1) c))
)

;; 分割字体描述参数 a|b|c  → ("a" "b" "c")
(defun OCS:splitDesc (desc / out i pos start)
  (setq out nil i 1 start 1)
  (while (<= i (strlen desc))
    (if (= (substr desc i 1) "|")
      (progn
        (setq out (append out (list (substr desc start (- i start)))))
        (setq start (1+ i))
      )
    )
    (setq i (1+ i))
  )
  (setq out (append out (list (substr desc start (1+ (- (strlen desc) start))))))
  out
)

;; 应用目标字体规则：保留 b/i，重写 charset 与 pitch/family（若描述中已带）
;; 返回新描述（无 ;）
(defun OCS:applyFamily (desc family target / parts out head p kv first)
  (setq parts (OCS:splitDesc desc) out nil head nil)
  (foreach p parts
    (cond
      ((= p "") nil)
      ((and (= (substr p 1 1) "b") (OCS:allDigits (substr p 2 100)) (not head))
       nil)  ; 位置参数在后面统一处理
      ((and (= (substr p 1 1) "i") (OCS:allDigits (substr p 2 100)) (not head))
       nil)
      ((not head) (setq head p))
      (T nil)
    )
  )
  ;; 重新按原始顺序构造：head 替换为 family；保留 b、i、c、pf 并按目标覆盖 c/pf
  (setq out nil)
  (setq first T)
  (foreach p parts
    (cond
      ((= p "") nil)
      (first
        (setq out (list family))
        (setq first nil)
        ;; 同一 token 可能是 "Arial|b1" 风格吗？不，已按 | 分割
      )
      ((and (= (substr p 1 1) "b") (OCS:allDigits (substr p 2 100)))
       (setq out (append out (list p))))
      ((and (= (substr p 1 1) "i") (OCS:allDigits (substr p 2 100)))
       (setq out (append out (list p))))
      ((and (= (substr p 1 1) "c") (OCS:allDigits (substr p 2 100)))
       (setq out (append out (list (strcat "c" (itoa (OCS:targetCharSet target)))))))
      ((and (= (substr p 1 1) "p") (= (substr p 2 1) "f") (OCS:allDigits (substr p 3 100)))
       (setq out (append out (list (strcat "pf" (itoa (OCS:targetPitchFamily target)))))))
      (T (setq out (append out (list p))))
    )
  )
  ;; 若描述原本没有任何 c/pf 参数，按目标规则补上（目标字体参数）
  (if (OCS:targetAppendParams target)
    (progn
      (if (not (OCS:hasParam out "c"))
        (setq out (append out (list (strcat "c" (itoa (OCS:targetCharSet target)))))))
      (if (not (OCS:hasParam out "pf"))
        (setq out (append out (list (strcat "pf" (itoa (OCS:targetPitchFamily target)))))))
    )
  )
  ;; 拼接
  (setq kv "")
  (foreach p out
    (if (= kv "") (setq kv p) (setq kv (strcat kv "|" p)))
  )
  kv
)

(defun OCS:hasParam (lst prefix / found p)
  (setq found nil)
  (foreach p lst
    (if (and (not found) (> (strlen p) 0)
             (= (substr p 1 (strlen prefix)) prefix))
      (setq found T)
    )
  )
  found
)

(defun OCS:allDigits (s / i ok ch)
  (setq ok T i 1)
  (if (= s "") (setq ok nil))
  (while (<= i (strlen s))
    (setq ch (substr s i 1))
    (if (not (and (>= ch "0") (<= ch "9"))) (setq ok nil))
    (setq i (1+ i))
  )
  ok
)

;; 目标字体参数（S01 结果通过 *OCS:FontTarget* 注入；缺省为已验证的
;; SimSun 规则：charset=134，pitch/family=22(0x16)=2|16|4）
(defun OCS:targetCharSet (target)
  (OCS:assocd "charSet" target 134)
)
(defun OCS:targetPitchFamily (target)
  (OCS:assocd "pitchFamily" target 22)
)
(defun OCS:targetAppendParams (target)
  (OCS:assocd "appendParams" target T)
)

;; 追加解析问题
(defun OCS:addIssue (st code pos msg)
  (list "i"   (OCS:assocd "i" st 1)
        "issues" (append (OCS:assocd "issues" st nil)
                        (list (list code pos (OCS:assocd "len" st 0) msg)))
        "changes" (OCS:assocd "changes" st 0)
        "len" (OCS:assocd "len" st 0))
)

;; 判断字体族是否已是目标族（不区分大小写；接受“宋体”）
(defun OCS:isTargetFamily (fam target / tf)
  (setq tf (OCS:assocd "family" target "SimSun"))
  (or (OCS:equalsIgnoreCase fam tf)
      (and (OCS:equalsIgnoreCase tf "SimSun")
           (or (OCS:equalsIgnoreCase fam "宋体")
               (OCS:equalsIgnoreCase fam "sim sun")
               (OCS:equalsIgnoreCase fam "SimSun")))
      (OCS:equalsIgnoreCase fam "宋体"))
)

(defun OCS:equalsIgnoreCase (a b)
  (= (OCS:lower a) (OCS:lower b))
)

(defun OCS:lower (s / out i ch up lo p)
  (setq up "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        lo "abcdefghijklmnopqrstuvwxyz"
        out "" i 1)
  (while (<= i (strlen s))
    (setq ch (substr s i 1))
    (setq p (vl-position ch (OCS:splitChars up)))
    (if p
      (setq out (strcat out (substr lo (1+ p) 1)))
      (setq out (strcat out ch))
    )
    (setq i (1+ i))
  )
  out
)

;;; 主扫描器（纯函数）
;;; 输入：
;;;   s       ： 文字原始内容（MTEXT 全量原始串 / 属性内容等）
;;;   target  ： (list (cons :family "SimSun") (cons :charSet 134)
;;;                     (cons :pitchFamily 36) (cons :appendParams T))
;;; 输出 plist：
;;;   (:text 新内容 :changes 修改数 :issues ((code pos len msg)...) )
;;; 规则（方案第 5 节）：
;;;   - 仅替换有效 \f、\F 指令中的字体族；
;;;   - %<...>% 字段整体保护（其中 \f 不是字体指令）；
;;;   - 转义 \\ 与 \{ \} 不作为格式开关；
;;;   - 保留其他一切格式码与原文字符；
;;;   - 解析失败只记录问题，不删除任何段落。
;;; =====================================================================
(defun OCS:NormalizeFontRuns (s target / st len out i c r desc endp err fam newDesc next)
  (if (not (OCS:stringp s))
    (list "text" s "changes" 0 "issues" (list (list "BAD_INPUT" 0 0 "输入不是字符串")))
    (progn
      (setq len (strlen s))
      (setq st  (list "i" 1 "issues" nil "changes" 0 "len" len))
      (setq out "")
      (setq i 1)
      (while (<= i len)
        (setq c (substr s i 1))
        (cond
          ;; 转义序列（\\、\{、\}、\; 等）：整体原样输出，不作为格式开关
          ;; 注意顺序：先判断转义，再判断 \f/\F（\f 也是合法转义之一，
          ;; 但作为格式指令时其后是描述文本，不会整体走转义分支）
          ((and (= c "\\") (< i len) (OCS:isEscapable (substr s (1+ i) 1)))
           (setq out (strcat out c (substr s (1+ i) 1)))
           (setq i (+ i 2))
          )
          ;; 字段范围保护：%< ... >% 整体原样输出
          ((and (= c "%") (< i len) (= (substr s (1+ i) 1) "<"))
           (setq next (OCS:scanFieldEnd s i len))
           (setq st (OCS:scanFieldSt s i len st))
           (setq out (strcat out (substr s i (- next i))))
           (setq i next)
          )
          ;; 字体名称可以以英文字母开头，如 Arial。
          ((and (= c "\\") (< i len)
                (or (= (substr s (1+ i) 1) "f") (= (substr s (1+ i) 1) "F")))
           (setq r (OCS:readFontDesc s (+ i 2) len))
           (setq desc (car r) endp (cadr r) err (caddr r))
           (if err
             (progn
               (setq st (OCS:addIssue st "UNTERMINATED_FONT" i err))
               ;; 保留原文，不删除任何段落（本指令按原样输出）
               (setq out (strcat out c (substr s (1+ i) 1)))
               (setq i (+ i 2))
             )
             (progn
               (setq fam (car (OCS:splitDesc (OCS:chompDesc desc))))
               (if (or (= fam "") (OCS:isTargetFamily fam target))
                 (progn
                   ;; 已是目标族：原样保留（幂等，不重复追加参数）
                   (setq out (strcat out c (substr s (1+ i) 1) desc ";"))
                   (setq i (1+ endp))
                 )
                 (progn
                   (setq newDesc (OCS:rewriteDesc (OCS:chompDesc desc) target))
                   (setq out (strcat out c (substr s (1+ i) 1) newDesc ";"))
                   (setq st (OCS:bumpChanges st))
                   (setq i (1+ endp))
                 )
               )
             )
           )
          )
          (T
           (setq out (strcat out c))
           (setq i (1+ i))
          )
        )
      )
      (list "text" out
            "changes" (OCS:assocd "changes" st 0)
            "issues" (OCS:assocd "issues" st nil))
    )
  )
)

;; 字母判断工具（字体名称允许英文字母开头）
(defun OCS:alphaChar (ch)
  (and (= (strlen ch) 1)
       (or (and (>= ch "a") (<= ch "z"))
           (and (>= ch "A") (<= ch "Z"))))
)

;; 转义字符：\ 后面这些字符属于“合法转义”，整体原样保留
;; 注意：f/F 不在此列，\f \F 要走字体指令分支（由 NormalizeFontRuns 的
;; 顺序保证：转义分支已排除 \f \F 后随非字母的情形）
(defun OCS:isEscapable (ch / lst)
  (setq lst (list "\\" "{" "}" ";" "P" "p" "H" "W" "T" "Q" "C" "c"
                   "S" "s" "A" "a" "L" "l" "~" "-" "+" " " "n" "^"))
  (and (= (strlen ch) 1) (vl-position ch lst))
)

;; 计算字段 %< ... >% 的结束位置：返回“下一扫描位置”（1-based，字段之后）
;; 若未闭合，返回 (1+ len)
(defun OCS:scanFieldEnd (s i len / depth c j closed)
  (setq j (+ i 2) depth 1 closed nil)
  (while (and (<= j len) (not closed))
    (setq c (substr s j 1))
    (cond
      ((= c "\\") (setq j (+ j 2)))
      ((and (= c "%") (< j len) (= (substr s (1+ j) 1) "<"))
       (setq depth (1+ depth) j (+ j 2)))
      ((and (= c ">") (< j len) (= (substr s (1+ j) 1) "%"))
       (setq depth (1- depth) j (+ j 2))
       (if (<= depth 0) (setq closed T)))
      (T (setq j (1+ j)))
    )
  )
  (if closed j (1+ len))
)

;; 带状态版本的字段扫描
(defun OCS:scanFieldSt (s i len st / depth c j closed)
  (setq j (+ i 2) depth 1 closed nil)
  (while (and (<= j len) (not closed))
    (setq c (substr s j 1))
    (cond
      ((= c "\\") (setq j (+ j 2)))
      ((and (= c "%") (< j len) (= (substr s (1+ j) 1) "<"))
       (setq depth (1+ depth) j (+ j 2)))
      ((and (= c ">") (< j len) (= (substr s (1+ j) 1) "%"))
       (setq depth (1- depth) j (+ j 2))
       (if (<= depth 0) (setq closed T)))
      (T (setq j (1+ j)))
    )
  )
  (if (not closed)
    (setq st (OCS:addIssue st "UNTERMINATED_FIELD" i "字段 %<...>% 未闭合"))
  )
  st
)

(defun OCS:bumpChanges (st)
  (list "i" (OCS:assocd "i" st 1)
        "issues" (OCS:assocd "issues" st nil)
        "changes" (1+ (OCS:assocd "changes" st 0))
        "len" (OCS:assocd "len" st 0))
)

;; 重写字体描述：替换族名，保留 b/i，按目标覆盖/追加 c、pf
(defun OCS:rewriteDesc (desc target / parts out first p fam kv)
  (setq parts (OCS:splitDesc desc) out nil first T fam nil)
  (foreach p parts
    (cond
      ((= p "") nil)
      (first
        (setq fam p)
        (setq out (list (OCS:assocd "family" target "SimSun")))
        (setq first nil)
      )
      ((and (= (substr p 1 1) "b") (OCS:allDigits (substr p 2 100)))
       (setq out (append out (list p))))
      ((and (= (substr p 1 1) "i") (OCS:allDigits (substr p 2 100)))
       (setq out (append out (list p))))
      ((and (= (substr p 1 1) "c") (OCS:allDigits (substr p 2 100)))
       (setq out (append out (list (strcat "c" (itoa (OCS:targetCharSet target)))))))
      ((and (= (substr p 1 1) "p") (= (substr p 2 1) "f") (OCS:allDigits (substr p 3 100)))
       (setq out (append out (list (strcat "pf" (itoa (OCS:targetPitchFamily target)))))))
      (T (setq out (append out (list p))))
    )
  )
  ;; 补目标参数
  (if (not (OCS:hasParam out "c"))
    (setq out (append out (list (strcat "c" (itoa (OCS:targetCharSet target)))))))
  (if (not (OCS:hasParam out "pf"))
    (setq out (append out (list (strcat "pf" (itoa (OCS:targetPitchFamily target)))))))
  ;; 拼接
  (setq kv "")
  (foreach p out
    (if (= kv "") (setq kv p) (setq kv (strcat kv "|" p)))
  )
  kv
)

;;; =====================================================================
;;; 预检：OCS:Preflight / OCS:ResolveSongFont
;;; =====================================================================

;; 目标字体解析（方案第 3 节）：
;; 1) 检测系统与 CAD 字体目录中的 SimSun 字体文件；
;; 2) 生成试验样式，写入 FontFile + SetFont，读回验证；
;; 3) 清空大字体并读回确认；
;; 4) 任一失败 → 在业务写入之前退出。
(defun OCS:ResolveSongFont ( / f res )
  ;; 扁平 plist（与 makeReport 一致）
  (setq res (list "ok" nil "family" "SimSun" "charSet" 134 "pitchFamily" 22
                  "fontFile" nil "fontFileSource" nil "bigFontEmpty" nil
                  "problems" nil "appendParams" T))
  ;; 候选字体文件（顺序即优先级；不接受 NSimSun/SimHei/STSong 顶替）
  (setq res (OCS:addProblem res "info" "候选字体文件扫描"))
  (setq f (OCS:findSimSunFile))
  (if (not f)
    (setq res (OCS:addProblem res "error"
      "未找到 SimSun 字体文件（simsun.ttc / simsun.ttf / SIMSUN.TTF），不能用其他字体替代"))
    (progn
      (setq res (OCS:putPair res "fontFile" f))
      (setq res (OCS:putPair res "fontFileSource" (OCS:fontFileSource f)))
    )
  )
  ;; 试验样式写入验证
  (setq res (OCS:putPair res "ok" (not (OCS:hasError res))))
  res
)

(defun OCS:addProblem (res level msg)
  (append res (list (list "problem" level msg)))
)
(defun OCS:putPair (res key val / out done item)
  (setq out nil done nil)
  (while res
    (setq item (car res))
    (cond
      ((OCS:consp item)
       (setq out (cons item out) res (cdr res)))
      ((and (not done) (equal item key))
       (setq out (cons val (cons key out)))
       (setq done T)
       (setq res (cdr (cdr res)))
      )
      (T
       (setq out (cons (cadr res) (cons item out)))
       (setq res (cdr (cdr res)))
      )
    )
  )
  (if (not done) (setq out (cons val (cons key out))))
  (reverse out)
)
(defun OCS:getVal (res key default / i n)
  ;; 固定三个参数：所有调用显式传入缺省值。
  (OCS:assocd key res default)
)

(defun OCS:findSimSunFile ( / winDir f)
  (setq winDir (getenv "WinDir"))
  (cond
    ((findfile "simsun.ttc")        (list (findfile "simsun.ttc") "simsun.ttc"))
    ((findfile "SIMSUN.TTC")        (list (findfile "SIMSUN.TTC") "SIMSUN.TTC"))
    ((findfile "simsun.ttf")        (list (findfile "simsun.ttf") "simsun.ttf"))
    ((and winDir (findfile (strcat winDir "\\Fonts\\simsun.ttc")))
     (list (findfile (strcat winDir "\\Fonts\\simsun.ttc")) "simsun.ttc"))
    ((and winDir (findfile (strcat winDir "\\Fonts\\simsun.ttf")))
     (list (findfile (strcat winDir "\\Fonts\\simsun.ttf")) "simsun.ttf"))
    (T nil)
  )
)

;; 字体文件来源：用于报告的原始名称；写入时优先使用 findfile 解析路径。
(defun OCS:fontFileSource ( pair )
  (if (OCS:consp pair) (cadr pair) pair)
)

;;; 日期：2026-10-13。试写和正式写入共用；接口成功必须再核对实际读回。
(defun OCS:songFontFileP (file)
  (and (OCS:stringp file) (> (strlen file) 0)
       (= (strcase (vl-filename-base file)) "SIMSUN")
       (member (strcase (vl-filename-extension file)) (list ".TTC" ".TTF")))
)

(defun OCS:fontState (obj phase / state data)
  (setq data (entget (vlax-vla-object->ename obj)))
  (setq state (list "file" (OCS:requireProp obj 'FontFile)
                    "font" (OCS:getStyleFont obj)
                    "dxf3" (OCS:assocd 3 data "") "dxf4" (OCS:assocd 4 data "")
                    "acadXdata" (assoc -3 (entget (vlax-vla-object->ename obj) '("ACAD")))))
  (setq state (OCS:putPair state "bindingMode" (OCS:fontBindingMode state)))
  (OCS:trace "FONT_STATE" (list "phase" phase "style" (OCS:safeProp obj 'Name) "state" state))
  state
)

;; 日期：2026-10-13。TTC 可由 SetFont 描述符绑定，此时两处文件名均为空。
;; 只允许两处均为宋体文件或均为空；非空错误文件和接口不一致仍拒绝。
(defun OCS:fontBindingMode (state / file dxf)
  (setq file (OCS:assocd "file" state nil) dxf (OCS:assocd "dxf3" state nil))
  (cond
    ((and (OCS:songFontFileP file) (OCS:songFontFileP dxf)) "file")
    ((and (equal file "") (equal dxf "")) "typeface")
    (T nil))
)

(defun OCS:fontStateMatches (state bold italic / font family)
  (setq font (OCS:assocd "font" state nil) family (OCS:assocd "family" font ""))
  (and (OCS:fontBindingMode state)
       (OCS:stringp family) (OCS:isTargetFamily family nil)
       (equal bold (OCS:assocd "bold" font nil))
       (equal italic (OCS:assocd "italic" font nil))
       (= 134 (OCS:assocd "charSet" font 0))
       (= 22 (OCS:assocd "pitchFamily" font 0)))
)

(defun OCS:fontStateStable (expected actual / font)
  (setq font (OCS:assocd "font" expected nil))
  (and (OCS:fontStateMatches actual (OCS:assocd "bold" font nil) (OCS:assocd "italic" font nil))
       (equal (OCS:fontBindingMode expected) (OCS:fontBindingMode actual)))
)

(defun OCS:writeSongFont (obj spec bold italic / files face faces selected path result state order answer errors preferred ent name)
  (setq files (OCS:assocd "fontFile" spec nil))
  (if (not (listp files)) (setq files (list files)))
  (setq preferred (OCS:assocd "setFontFamily" spec "SimSun"))
  (setq faces (list preferred (if (= preferred "宋体") "SimSun" "宋体")) answer nil errors nil)
  ;; 日期：2026-10-13。entmod 会重置部分 CAD 的字体描述符，必须先清大字体。
  ;; bold/italic 已由调用者在任何写入之前保存；SetFont 后只允许只读核对。
  (setq ent (vlax-vla-object->ename obj) name (OCS:requireProp obj 'Name))
  (setq result (OCS:clearBigFont ent name))
  (if (OCS:errp result)
    (setq faces nil errors (list (strcat "大字体预清空失败：" (OCS:errmsg result)))))
  (foreach face faces
    (if (not answer)
      (progn
        (setq selected nil)
        ;; findfile 解析到的完整路径优先；不再先试现场已失败的裸文件名。
        (foreach path files
          (if (and (not selected) (OCS:stringp path) (> (strlen path) 0))
            (progn
              (setq result (OCS:writeCall 'vla-put-FontFile (list obj path)))
              (if (vl-catch-all-error-p result)
                (setq errors (cons (vl-catch-all-error-message result) errors))
                (setq selected path)))))
        (if selected
          (progn
            (OCS:fontState obj "after-FontFile")
            (setq result (OCS:writeCall 'vla-SetFont (list obj face bold italic 134 22)))
            (if (vl-catch-all-error-p result)
              (setq errors (cons (vl-catch-all-error-message result) errors))
              (progn
                (setq state (OCS:fontState obj "after-SetFont") order "clearBigFont -> FontFile -> SetFont")
                ;; 不再重写 FontFile：现场证据显示这会清空已正确解析的宋体描述符。
                (if (and (not (vl-catch-all-error-p result)) (OCS:fontStateMatches state bold italic))
                  (setq answer (list "ok" T "setFontFamily" face "fontFileApplied" selected "writeOrder" order "state" state))
                  (setq errors (cons (strcat face "：字体文件、字体族、字符集或粗斜体读回不匹配") errors))))))))))
  (if answer
    (progn
      (setq result (OCS:checkBigFontEmpty ent name))
      (if (OCS:errp result)
        (setq answer nil errors (cons (strcat "设置宋体后大字体校验失败：" (OCS:errmsg result)) errors)))))
  (if (not answer)
    (setq answer (list "ok" nil "error" (strcat "宋体写入读回失败：" (OCS:fmt (reverse errors))))))
  (OCS:trace "FONT_WRITE_RESULT" answer)
  answer
)

;; 在临时样式上验证写入/读回
(defun OCS:probeFontBody (res name / ent obj created writeResult key expected)
  (setq created (OCS:writeCall 'entmake
    (list (list (cons 0 "STYLE") (cons 100 "AcDbSymbolTableRecord")
      (cons 100 "AcDbTextStyleTableRecord") (cons 2 name) (cons 70 0)
      (cons 40 0.0) (cons 41 1.0) (cons 50 0.0) (cons 71 0) (cons 42 0.2)
      (cons 3 (OCS:styleBaseFont)) (cons 4 "")))))
  (setq ent (tblobjname "STYLE" name))
  (if (or (vl-catch-all-error-p created) (not ent))
    (OCS:addProblem res "error" "创建试验文字样式失败")
    (progn
      (setq *OCS:Wrote* T obj (vlax-ename->vla-object ent))
      (setq writeResult (OCS:writeSongFont obj res :vlax-false :vlax-false))
      (if (not (OCS:assocd "ok" writeResult nil))
        (setq res (OCS:addProblem res "error" (OCS:assocd "error" writeResult "宋体试写失败")))
        (progn
          (foreach key (list "setFontFamily" "fontFileApplied" "writeOrder")
            (setq res (OCS:putPair res key (OCS:assocd key writeResult nil))))
          (setq res (OCS:verifyBigFontClear res ent name))
          (setq expected (OCS:assocd "state" writeResult nil))
          (if (not (OCS:fontStateStable expected (OCS:fontState obj "probe-after-check")))
            (setq res (OCS:addProblem res "error" "临时样式只读复核后宋体绑定不匹配")))
          (if (not (OCS:hasError res))
            (if (equal *OCS:ConversionMode* 'fast)
              (progn
                (setq res (OCS:putPair res "probeExpected" expected))
                (OCS:trace "PROBE_REGEN_DEFERRED" (list "style" name "regen" "final")))
              (progn
                (if *OCS:ConversionMode* (OCS:timerPhase "试写全视口再生"))
                (OCS:mustCall 'vla-Regen (list (OCS:activeDoc) 1))
                (if *OCS:ConversionMode* (OCS:timerPhase "试写读回与清理"))
                (if (not (OCS:fontStateStable expected (OCS:fontState obj "probe-after-regen")))
                  (setq res (OCS:addProblem res "error" "临时样式再生后宋体绑定读回不匹配"))))))))
      ;; 临时样式由 verifyFontWrite 或最终再生读回出口清理。
      res))
)

(defun OCS:hasError (res / p)
  ;; 扫描列表中是否有 error 级 problem（foreach+consp，避免 assoc 对扁平裸字符串报错）
  (OCS:findError res)
)
(defun OCS:findError (res / found item)
  (setq found nil)
  (foreach item res
    (if (and (OCS:consp item) (equal (car item) "problem")
             (OCS:consp (cdr item)) (equal (cadr item) "error"))
      (setq found T)
    )
  )
  found
)

(defun OCS:tempStyleName ()
  (OCS:unusedStyleName "OCS_TMP_VERIFY_STYLE" 0)
)

(defun OCS:unusedStyleName (prefix index / name)
  (setq name (strcat prefix "_" (itoa index)))
  (while (tblobjname "STYLE" name)
    (setq index (1+ index) name (strcat prefix "_" (itoa index))))
  name
)

(defun OCS:styleBaseFont ()
  ;; 样式基字体使用普通 txt，若不可用退回 romans；与目标字体无关
  (if (findfile "txt.shx") "txt.shx" (if (findfile "romans.shx") "romans.shx" "simplex.shx"))
)

(defun OCS:deleteStyleIfExists (name / ent)
  (setq ent (tblobjname "STYLE" name))
  (if ent
    (OCS:writeCall 'vla-Delete (list (vlax-ename->vla-object ent)))
  )
)

;; 日期：2026-10-13。写入由 writeSongFont 前置清理完成，此处只读。
(defun OCS:verifyBigFontClear (res ent name / r)
  (setq r (OCS:checkBigFontEmpty ent name))
  (if (OCS:errp r)
    (setq res (OCS:addProblem res "error"
                (strcat "大字体只读校验失败：" (OCS:errmsg r))))
    (setq res (OCS:putPair res "bigFontEmpty" T)))
  res
)

(defun OCS:ensureBigFont4 (e val / o r)
  (setq o (vlax-ename->vla-object (cdr (assoc -1 e))))
  (setq r (OCS:writeCall 'vla-put-BigFontFile (list o val)))
  (if (vl-catch-all-error-p r)
    ;; 文档不允许空字符串，但允许非空；写入失败则用 entmod 补组码 4
    (OCS:writeCall 'entmod (list (OCS:substDxf4 val e)))
  )
  T
)

;; 替换组码 4（无则追加），返回新 entlist；entmod 错误以 (:error . msg) 表示
(defun OCS:substDxf4 (val e / out found r pair)
  (setq out nil found nil)
  (foreach pair e
    (if (= (car pair) 4)
      (progn
        (setq found T)
        (setq out (append out (list (cons 4 val))))
      )
      (setq out (append out (list pair)))
    )
  )
  (if (not found)
    (setq out (append out (list (cons 4 val))))
  )
  (setq r (OCS:writeCall 'entmod (list out)))
  (if (vl-catch-all-error-p r)
    (cons "error" (vl-catch-all-error-message r))
    (if (null r) (cons "error" "entmod 返回 nil") out)
  )
)

;;; =====================================================================
;;; 环境预检 OCS:Preflight
;;; =====================================================================

;;; 日期：2026-10-17。必须读回完整撤销与活动分组，不能只凭接口未抛错。
(defun OCS:undoAllP (ctl)
  (and (equal (type ctl) 'INT)
       (/= 0 (logand ctl 1)) (= 0 (logand ctl 2)))
)

(defun OCS:undoGroupActiveP (ctl)
  (and (OCS:undoAllP ctl) (/= 0 (logand ctl 8)))
)

(defun OCS:Preflight ( / res acadObj undoctl)
  (setq res (list "ok" nil))
  ;; 1. AutoLISP/Visual LISP/ActiveX（只探测，不执行任何命令）
  (setq res (OCS:putPair res "acadver" (getvar "ACADVER")))
  (setq res (OCS:putPair res "product"  (getvar "PRODUCT")))
  (setq res (OCS:putPair res "lispys"   (getvar "LISPSYS")))
  (setq res (OCS:putPair res "platform" (getvar "PLATFORM")))
  (setq acadObj (vl-catch-all-apply 'vlax-get-acad-object nil))
  (if (vl-catch-all-error-p acadObj)
    (setq res (OCS:addProblem res "error" "Visual LISP/ActiveX 不可用"))
  )
  ;; 2. 排除关闭、单步限制及外部撤销分组；不改用户的撤销设置。
  (setq undoctl (OCS:logVar "UNDOCTL"))
  (setq res (OCS:putPair res "undoctl" undoctl))
  (if (not (OCS:undoAllP undoctl))
    (setq res (OCS:addProblem res "error"
      "图纸撤销关闭、受单步限制或状态不可读，不能保证一次 U 恢复；请先检查 UNDO 设置"))
  )
  (if (and (equal (type undoctl) 'INT) (/= 0 (logand undoctl 8)))
    (setq res (OCS:addProblem res "error" "已有外部撤销分组，不能保证只撤销本次操作")))
  ;; 3. 文档可写（锁定/只读）
  (setq res (OCS:checkDocWritable res))
  ;; 4. 字体解析
  (setq res (OCS:putPair res "font" (OCS:ResolveSongFont)))
  (if (OCS:findError (OCS:getVal res "font" nil))
    (setq res (OCS:addProblem res "error" "宋体字体解析失败（详见 :font）"))
  )
  ;; 5. 关键接口存在性
  (setq res (OCS:checkInterfaces res))
  (setq res (OCS:putPair res "ok" (not (OCS:findError res))))
  res
)

(defun OCS:checkDocWritable (res / doc ro)
  (setq doc (OCS:activeDoc))
  (if (not doc)
    (OCS:addProblem res "error" "无法获取活动文档")
    (progn
      (setq ro (vl-catch-all-apply 'vla-get-ReadOnly (list doc)))
      ;; 只读降级为警告：部分克隆引擎（天正/浩辰内核）该属性存根恒返 TRUE，
      ;; 若图纸真只读，后续写入会被 vl-catch-all 拦截并走回滚，不会损坏图纸。
      (if (and (not (vl-catch-all-error-p ro)) (equal ro :vlax-true))
        (OCS:addProblem res "warn" "文档报告为只读（引擎可能误报；写入失败将自动回滚）")
        res
      )
    )
  )
)

(defun OCS:checkInterfaces (res / doc)
  (setq doc (OCS:activeDoc))
  (if (not doc)
    (OCS:addProblem res "error" "ActiveX 文档不可用")
    (progn
      (if (and (not (equal *OCS:ConversionMode* 'styles))
               (not (OCS:methodOk doc 'vla-get-Blocks)))
        (setq res (OCS:addProblem res "error" "Blocks 集合接口不可用")))
      res
    )
  )
)

(defun OCS:activeDoc ( / acad doc)
  (setq acad (vl-catch-all-apply 'vlax-get-acad-object nil))
  (if (vl-catch-all-error-p acad) nil
    (progn
      (setq doc (vl-catch-all-apply 'vla-get-ActiveDocument (list acad)))
      (if (vl-catch-all-error-p doc) nil doc)
    )
  )
)
(defun OCS:activeDoc* ()
  (vla-get-ActiveDocument (vlax-get-acad-object))
)

;;; =====================================================================
;;; 样式收集 OCS:CollectStyles
;;; 方案第 3 节：DXF 70 位 1 = 形文件记录，位 16 = 外参依赖；
;;; 不按名称含 "|" 判断；Standard 与注释性样式照常处理。
;;; =====================================================================

(defun OCS:CollectStyles ( / res ent lst e flg name)
  (setq res (list "normal" nil "shape" nil "xref" nil "vertical" nil "count" 0))
  (OCS:setStage "读取文字样式表 STYLE")
  (setq ent (tblnext "STYLE" T))
  (while ent
    (setq flg (OCS:assocd 70 ent 0)
          name (OCS:assocd 2 ent ""))
    (OCS:setStage (strcat "扫描文字样式 " name))
    (cond
      ((/= 0 (logand flg 1))
       ;; 形文件记录（LOAD 请求）→ 跳过并分类记录
       (setq res (OCS:lstAppend res "shape" name))
      )
      ((/= 0 (logand flg 16))
       ;; 外部参照依赖记录 → 跳过并分类记录
       (setq res (OCS:lstAppend res "xref" name))
      )
      (T
       (setq res (OCS:lstAppend res "normal"
                  (list "name" name
                        "flags" flg
                        "vertical" (/= 0 (logand flg 4))
                        "annotative" (OCS:isAnnotativeStyle (tblobjname "STYLE" name))
                        "bigFontBefore" (OCS:assocd 4 ent "")
                        "fontFileBefore" (OCS:assocd 3 ent "")
                        "before" (OCS:styleSnapshot (tblobjname "STYLE" name))
                        "fontBefore" (OCS:getStyleFont (vlax-ename->vla-object (tblobjname "STYLE" name)))
                        "dxf" ent)))
      )
    )
    (setq ent (tblnext "STYLE" nil))
  )
  (setq res (OCS:putPair res "count" (length (OCS:getVal res "normal" nil))))
  res
)

(defun OCS:lstAppend (res key val)
  (OCS:putPair res key (if *OCS:CollectReverse*
    (cons val (OCS:getVal res key nil))
    (append (OCS:getVal res key nil) (list val))))
)

;; 注释性判断：组码 1071 不含注释位；注释性在组码 70 无位，
;; 通过扩展数据/对象模型的 Annotative 属性判断；此处用
;; entget 的 1071 之外，另查 (assoc 1071 ...) 不可靠 → 用对象接口。
(defun OCS:isAnnotativeStyle (ent / o r)
  (setq o (vlax-ename->vla-object ent))
  (setq r (vl-catch-all-apply 'vla-get-Annotative (list o)))
  (if (vl-catch-all-error-p r) nil
    (equal r :vlax-true)
  )
)

;;; =====================================================================
;;; 图块与宿主收集 OCS:CollectHosts
;;; 方案第 4 节：以 Blocks 集合为主入口；按句柄去重；
;;; 遇外参块停止进入；动态块同时扫描原始定义与匿名表示；
;;; 标注/表格等生成的匿名显示块按来源分类处理。
;;; =====================================================================

(defun OCS:CollectHosts ( / res doc blocks count i blk key *OCS:CollectReverse* *OCS:SeenTrie*
                          *OCS:FastGeometry* *OCS:FastTexts* *OCS:FastEmptyRefs*
                          *OCS:BlockCache* *OCS:ConstantBlocks* *OCS:ScanBlocksCollection*
                          *OCS:EmptyBlockDefs* *OCS:EmptyRefCacheHits*)
  (setq *OCS:CollectReverse* T)
  (setq *OCS:FastGeometry* 0 *OCS:FastTexts* 0 *OCS:FastEmptyRefs* 0 *OCS:EmptyRefCacheHits* 0)
  (setq res (list "blocks" 0 "xrefBlocks" 0 "displayBlocks" 0
                  "entities" 0 "attribs" 0 "unknown" 0 "nonTextExcluded" 0
                  "blockList" nil "skipped" nil))
  (setq doc (OCS:activeDoc))
  (if (not doc)
    (OCS:addProblem res "error" "无法获取活动文档")
    (progn
      (OCS:setStage "读取图块集合 Blocks")
      (setq blocks (OCS:requireProp doc 'Blocks)
            count (OCS:requireProp blocks 'Count))
      (setq *OCS:ScanBlocksCollection* blocks)
      (setq i 1)
      (while (<= i count)
        (OCS:setStage (strcat "读取图块集合 Blocks，索引 " (itoa (1- i))))
        (setq blk (OCS:safeItem blocks i))
        (if blk
          (setq res (OCS:collectBlock res doc blk))
        )
        (setq i (1+ i))
      )
      (foreach key (list "hosts" "skipped" "blockList" "tchCandidates")
        (setq res (OCS:putPair res key (reverse (OCS:getVal res key nil)))))
      (if (equal *OCS:ConversionMode* 'fast)
        (progn
          (setq res (OCS:putPair res "geometrySkipped" (+ (OCS:getVal res "geometrySkipped" 0) *OCS:FastGeometry*)))
          (setq res (OCS:putPair res "styleText" (+ (OCS:getVal res "styleText" 0) *OCS:FastTexts*)))
          (setq res (OCS:putPair res "emptyBlockRefs" *OCS:FastEmptyRefs*))
          (setq res (OCS:putPair res "emptyRefCacheHits" *OCS:EmptyRefCacheHits*))))
      res
    )
  )
)

(defun OCS:safeItem (coll i)
  (OCS:mustCall 'vla-Item (list coll (1- i)))
)

(defun OCS:collectBlock (res doc blk / name isXref ownerH handle btype)
  (setq name (OCS:requireProp blk 'Name)
        handle (OCS:requireProp blk 'Handle))
  (if (not name)
    res
    (progn
      (OCS:setStage (strcat "扫描图块 " name " [" handle "]"))
      (setq isXref (OCS:boolProp blk 'IsXRef))
      (if (equal *OCS:ConversionMode* 'fast)
        (setq *OCS:BlockCache* (cons (cons (strcase name) (or isXref (OCS:strContains name "|"))) *OCS:BlockCache*)))
      ;; 匿名块分类：动态块表示(*U...)、标注/表格显示缓存(*D.../*T...)、其他
      (setq btype (OCS:classifyBlockName name))
      (cond
        ;; 外部参照块：停止进入，不跨外部数据库
        ((or isXref (OCS:strContains name "|"))
         (setq res (OCS:putPair res "xrefBlocks" (1+ (OCS:getVal res "xrefBlocks" 0))))
         (setq res (OCS:lstAppend res "skipped" (list "XREF_BLOCK" handle name)))
        )
        ((equal btype "display-cache")
         ;; 标注/表格等的显示缓存：交由其源宿主处理，不直接改写
         (setq res (OCS:putPair res "displayBlocks" (1+ (OCS:getVal res "displayBlocks" 0))))
         (setq res (OCS:lstAppend res "skipped" (list "DISPLAY_CACHE" handle name)))
        )
        (T
         (setq res (OCS:putPair res "blocks" (1+ (OCS:getVal res "blocks" 0))))
         (setq res (OCS:lstAppend res "blockList" (list "name" name "handle" handle "obj" blk)))
         ;; 扫描块内实体
         (setq res (OCS:scanBlockContents res doc blk name handle))
        )
      )
      res
    )
  )
)

;; 匿名块来源分类（方案第 4 节第 6 条）
(defun OCS:classifyBlockName (name / n)
  (setq n (strcase name))
  (cond
    ((= (substr n 1 2) "*U") "dynamic-repr")
    ((or (= (substr n 1 2) "*D") (= (substr n 1 2) "*T")) "display-cache")
    (T "named")
  )
)

(defun OCS:scanBlockContents (res doc blk bname bhandle / count scan ent data i nextProgress spaceP started *OCS:ScanContext*)
  (if (equal *OCS:ConversionMode* 'fast) (setq started (OCS:logVar "MILLISECS")))
  (setq res (if (equal *OCS:ConversionMode* 'fast)
    (progn
      (setq count (OCS:requireProp blk 'Count))
      (setq spaceP (or (= (strcase bname) "*MODEL_SPACE") (= (substr (strcase bname) 1 12) "*PAPER_SPACE")))
      (setq scan (vl-catch-all-apply
        (if spaceP 'OCS:spaceCandidates 'OCS:dxfCandidates)
        (if spaceP (list blk count) (list bname count))))
      (if (vl-catch-all-error-p scan) (OCS:fail (vl-catch-all-error-message scan)))
      (if (not scan)
        (progn
          (OCS:trace "SCAN_FALLBACK" (list bname bhandle count "实体数量或类型无法核对"))
          (setq res (OCS:putPair res "scanFallbacks" (1+ (OCS:getVal res "scanFallbacks" 0))))
          (OCS:scanBlockItems res doc blk bname bhandle))
        (progn
          (setq i 0 nextProgress 1000)
          (foreach ent (car scan)
            (setq *OCS:ScanContext* (list "block" bname "blockHandle" bhandle "count" count))
            (setq data (entget ent))
            (if (OCS:knownEmptyBlockRefP data)
              (setq *OCS:FastEmptyRefs* (1+ *OCS:FastEmptyRefs*)
                    *OCS:EmptyRefCacheHits* (1+ *OCS:EmptyRefCacheHits*))
              (setq res (OCS:visitEntity res doc (vlax-ename->vla-object ent) (list "block" bname bhandle))))
            (setq i (1+ i))
            (if (>= i nextProgress)
              (progn
                (princ (strcat "\n读取候选 " bname "，已处理 " (itoa i) " 个。"))
                (OCS:trace "CANDIDATE_PROGRESS" (list bname i))
                (OCS:logFlush)
                (setq nextProgress (+ nextProgress 1000)))))
          (setq res (OCS:putPair res "geometrySkipped" (+ (OCS:getVal res "geometrySkipped" 0) (cadr scan))))
          (setq res (OCS:putPair res "styleText" (+ (OCS:getVal res "styleText" 0) (caddr scan))))
          (if (nth 3 scan)
            (setq res (OCS:putPair res "nativeFiltered" (+ (OCS:getVal res "nativeFiltered" 0) (nth 3 scan)))))
          (if (and (nth 4 scan) (> (nth 4 scan) 0))
            (progn
              (setq res (OCS:putPair res "unknown" (+ (OCS:getVal res "unknown" 0) (nth 4 scan))))
              (setq res (OCS:lstAppend res "skipped" (list "SPACE_SELECTION_GAP" bhandle (nth 4 scan))))))
          res)))
    (OCS:scanBlockItems res doc blk bname bhandle)))
  (if (equal *OCS:ConversionMode* 'fast)
    (OCS:trace "BLOCK_SCAN_DONE" (list "block" bname "entities" count
      "seconds" (OCS:elapsedSeconds started (OCS:logVar "MILLISECS"))
      "candidates" (if scan (length (car scan)) nil))))
  res
)

;; 日期：2026-11-04。空间实体由 CAD 原生筛选，避免模型空间缺少 BLOCK -2 时逐对象回退。
(defun OCS:spaceCandidates (blk expected / layout scope all selected total count i ent candidates valid)
  (setq layout (OCS:requireProp (OCS:requireProp blk 'Layout) 'Name)
        scope (list (cons 410 layout)))
  (princ (strcat "\nCAD 原生筛选 " layout "，数据库实体 " (itoa expected) " 个..."))
  (OCS:trace "SSGET_BEGIN" (list layout expected))
  (OCS:logFlush)
  (setq all (ssget "_X" scope) total (if all (sslength all) 0) all nil)
  (setq selected (ssget "_X" (append scope
    (list (cons -4 "<NOT")
      (cons 0 "TEXT,LINE,ARC,CIRCLE,ELLIPSE,SPLINE,LWPOLYLINE,POLYLINE,POINT,HATCH,SOLID,3DSOLID,3DFACE,TRACE,RAY,XLINE,REGION,VIEWPORT,MLINE,IMAGE,WIPEOUT,OLE2FRAME,PDFUNDERLAY")
      (cons -4 "NOT>")))))
  (setq count (if selected (sslength selected) 0) i 0 valid T)
  (OCS:trace "SSGET_READY" (list "layout" layout "database" expected "selectable" total "candidates" count))
  (OCS:logFlush)
  (princ (strcat "\nCAD 原生筛选完成 " layout "，候选 " (itoa count) " 个。"))
  (while (and valid (< i count))
    ;; ssname 对大于 32767 的索引要求实数。
    (setq ent (ssname selected (+ 0.0 i)))
    (if ent (setq candidates (cons ent candidates)) (setq valid nil))
    (setq i (1+ i)))
  (setq selected nil)
  (if (and valid (<= count total) (<= total expected) (or (= expected 0) (> total 0)))
    (list (reverse candidates) 0 0 (- total count) (- expected total)))
)

(defun OCS:knownEmptyBlockRefP (data / name)
  (setq name (OCS:assocd 2 data nil))
  (and (= (OCS:assocd 0 data "") "INSERT") (= (OCS:assocd 66 data 0) 0)
       (OCS:stringp name) (/= name "") (member (strcase name) *OCS:EmptyBlockDefs*))
)

(defun OCS:emptyBlockRefP (obj / data has name)
  (setq data (entget (vlax-vla-object->ename obj)))
  (if data
    (if (OCS:knownEmptyBlockRefP data)
      (progn (setq *OCS:EmptyRefCacheHits* (1+ *OCS:EmptyRefCacheHits*)) T)
      (progn
      (setq has (vl-catch-all-apply 'vla-get-HasAttributes (list obj)))
      (if (vl-catch-all-error-p has) (OCS:fail (vl-catch-all-error-message has)))
      (cond
        ((equal has :vlax-false)
         (setq name (OCS:assocd 2 data nil))
         (if (and (= (OCS:assocd 0 data "") "INSERT") (= (OCS:assocd 66 data 0) 0)
                  (OCS:stringp name) (/= name ""))
           (setq *OCS:EmptyBlockDefs* (cons (strcase name) *OCS:EmptyBlockDefs*)))
         T)
        ((equal has :vlax-true) nil)
        (T (OCS:fail "无效的 HasAttributes 属性")))))
    nil)
)

;; 日期：2026-11-04。先收集候选，再交给原有处理器。属性实例仍由 INSERT 读取。
(defun OCS:dxfCandidates (bname expected / ent data typ count geometry texts candidates invalid nextProgress canonical)
  (setq ent (cdr (assoc -2 (tblsearch "BLOCK" bname)))
        count 0 geometry 0 texts 0 nextProgress 5000)
  (while (and ent (not invalid))
    (setq data (entget ent) typ (cdr (assoc 0 data)))
    (cond
      ((not typ) (setq invalid T))
      ((= typ "ENDBLK") (setq ent nil))
      ((member typ '("ATTRIB" "VERTEX" "SEQEND")))
      (T
       (setq count (1+ count))
       (cond
         ((> count expected) (setq invalid T))
         ((= typ "TEXT") (setq texts (1+ texts)))
         ((member typ '("LINE" "ARC" "CIRCLE" "ELLIPSE" "SPLINE" "LWPOLYLINE" "POLYLINE"
                        "POINT" "HATCH" "SOLID" "3DSOLID" "3DFACE" "TRACE" "RAY" "XLINE"
                        "REGION" "VIEWPORT" "MLINE" "IMAGE" "WIPEOUT" "OLE2FRAME" "PDFUNDERLAY"))
          (setq geometry (1+ geometry)))
         (T
          ;; BLOCK 表 -2 引用仅供 entget/entnext，按句柄取得可用于 ActiveX 的实体名。
          (setq canonical (cdr (assoc 5 data)))
          (if canonical (setq canonical (handent canonical)))
          (if canonical (setq candidates (cons canonical candidates)) (setq invalid T))))))
    (if (>= count nextProgress)
      (progn
        (princ (strcat "\n候选过滤 " bname "，已检查 " (itoa count) " / " (itoa expected) " 个实体。"))
        (OCS:trace "SCAN_PROGRESS" (list bname count expected))
        (OCS:logFlush)
        (setq nextProgress (+ nextProgress 5000))))
    (if (and ent (not invalid)) (setq ent (entnext ent))))
  (if (and (not invalid) (= count expected)) (list (reverse candidates) geometry texts))
)

(defun OCS:scanBlockItems (res doc blk bname bhandle / ents count i e label nextProgress *OCS:ScanContext*)
  (setq ents blk) ; Block 本身就是实体集合
  (setq label (strcat "扫描图块 " bname " [" bhandle "]"))
  (OCS:setStage label)
  (setq count (OCS:requireProp ents 'Count) i 1 nextProgress 5000)
  (vlax-for e ents
    (setq *OCS:ScanContext* (list "block" bname "blockHandle" bhandle "index" (1- i) "count" count))
    (if (equal *OCS:ConversionMode* 'fast)
      (progn
        (setq *OCS:Stage* (strcat label "，实体索引 " (itoa (1- i)))))
      (OCS:setStage (strcat label "，实体索引 " (itoa (1- i)))))
    (if e (setq res (OCS:visitEntity res doc e (list "block" bname bhandle))))
    (if (and (equal *OCS:ConversionMode* 'fast) (>= i nextProgress))
      (progn
        (princ (strcat "\n兼容扫描 " bname "，已检查 " (itoa i) " / " (itoa count) " 个实体。"))
        (OCS:trace "SCAN_PROGRESS" (list "fallback" bname i count))
        (OCS:logFlush)
        (setq nextProgress (+ nextProgress 5000))))
    (setq i (1+ i))
  )
  res
)

;; 实体访问（去重按句柄）
(defun OCS:visitEntity (res doc e ctx / typ handle seen)
  (setq typ (OCS:safeProp e 'ObjectName))
  (cond
    ((and (equal *OCS:ConversionMode* 'fast) typ
          (equal (OCS:mapClass typ) "text"))
     (setq *OCS:FastTexts* (1+ *OCS:FastTexts*)) res)
    ((and (equal *OCS:ConversionMode* 'fast) typ (OCS:geometryClassP typ))
     (setq *OCS:FastGeometry* (1+ *OCS:FastGeometry*)) res)
    ((and (equal *OCS:ConversionMode* 'fast) typ (equal (OCS:mapClass typ) "blockref") (OCS:emptyBlockRefP e))
     (setq *OCS:FastEmptyRefs* (1+ *OCS:FastEmptyRefs*)) res)
    ((not typ)
     (setq res (OCS:putPair res "unknown" (1+ (OCS:getVal res "unknown" 0))))
     (OCS:lstAppend res "skipped" (list "UNKNOWN_OBJECT" "?" (OCS:ctxStr ctx))))
    (T
     (setq handle (OCS:requireProp e 'Handle))
     (setq seen (OCS:seenP res handle))
     (if (not seen)
       (progn
         (setq res (OCS:markSeen res handle))
         (OCS:setStage (strcat "扫描实体 " typ " [" handle "] " (OCS:ctxStr ctx)))
         (setq res (OCS:handleEntity res doc e typ ctx handle))))
     res))
)

(defun OCS:ctxStr (ctx)
  (if (null ctx) "-"
    (if (= (car ctx) "block")
      (strcat "块:" (cadr ctx))
      (strcat "空间:" (cadr ctx))
    )
  )
)

;; 记录处理
(defun OCS:seenP (res h)
  (and h (if (equal *OCS:ConversionMode* 'fast)
    (OCS:trieSeen *OCS:SeenTrie* h)
    (vl-position h (OCS:getVal res "seen" nil))))
)
(defun OCS:markSeen (res h)
  (if h
    (if (equal *OCS:ConversionMode* 'fast)
      (progn (setq *OCS:SeenTrie* (OCS:trieAdd *OCS:SeenTrie* h 1)) res)
      (OCS:putPair res "seen" (cons h (OCS:getVal res "seen" nil))))
    res
  )
)

;; 日期：2026-11-04。句柄前缀树按字符查找，避免随实体总数增长的列表查重。
(defun OCS:trieSeen (node handle / i)
  (setq i 1)
  (while (and node (<= i (strlen handle)))
    (setq node (OCS:assocd (substr handle i 1) node nil) i (1+ i)))
  (OCS:assocd "" node nil)
)

(defun OCS:trieAdd (node handle i / key)
  (if (> i (strlen handle))
    (OCS:putPair node "" T)
    (progn
      (setq key (substr handle i 1))
      (OCS:putPair node key (OCS:trieAdd (OCS:assocd key node nil) handle (1+ i)))))
)

;; 按对象类型分发
(defun OCS:handleEntity (res doc e typ ctx handle / cls)
  (setq cls (if *OCS:CheckOnly* "other" (OCS:mapClass typ)))
  (if (not *OCS:CompactScan*)
    (OCS:trace "ENTITY" (list "handle" handle "type" typ "class" cls "context" ctx "layer" (OCS:safeProp e 'Layer))))
  (cond
    ((OCS:fontlessProClassP typ)
     (OCS:trace "NON_TEXT_EXCLUDED" (list "handle" handle "type" typ "reason" "用户确认桥架及配件无文字"))
     (OCS:putPair res "nonTextExcluded" (1+ (OCS:getVal res "nonTextExcluded" 0))))
    ((equal cls "text")     (OCS:collectTextHost res doc e ctx handle typ))
    ((equal cls "mtext")    (OCS:collectTextHost res doc e ctx handle typ))
    ((equal cls "attrib")   (OCS:collectAttrib res doc e ctx handle typ))
    ((equal cls "attdef")   (OCS:collectAttrib res doc e ctx handle typ))
    ((equal cls "dim")      (OCS:collectDim res doc e ctx handle typ))
    ((equal cls "mleader")  (OCS:collectMLeader res doc e ctx handle typ))
    ((equal cls "leader")   (OCS:collectLeader res doc e ctx handle typ))
    ((equal cls "table")    (OCS:collectTable res doc e ctx handle typ))
    ((equal cls "tolerance")(OCS:collectTolerance res doc e ctx handle typ))
    ((equal cls "blockref") (OCS:collectBlockRef res doc e ctx handle typ))
    ((equal cls "attribute-dest") res) ; 由 blockref 处理
    (T
     ;; 专业/代理对象：记录为未覆盖
     (if (OCS:isUnknownClass typ)
       (progn
         (if (and *OCS:CheckOnly* (OCS:tchKind typ))
           (setq res (OCS:lstAppend res "tchCandidates"
             (list "obj" e "type" typ "handle" handle "ctx" ctx))))
         (setq res (OCS:putPair res "unknown" (1+ (OCS:getVal res "unknown" 0))))
         (OCS:trace "UNSUPPORTED_OBJECT" (list handle typ ctx))
         (setq res (OCS:lstAppend res "skipped"
                      (list "PROXY_OR_PRO" handle (strcat typ "@" (OCS:ctxStr ctx)))))
       )
     )
     res
    )
  )
)

(defun OCS:isUnknownClass (typ)
  (not (OCS:knownClass typ))
)

(defun OCS:fontlessProClassP (typ)
  ;; 日期：2026-10-14。用户明确确认这两类没有文字；不扩展到其他天正对象。
  (member (strcase typ) (list "TDBECABLETRY" "TDBEFITTING" "TCH_CABLETRY" "TCH_EFITTING"))
)

(defun OCS:knownClass (typ)
  (or (OCS:fontlessProClassP typ) (/= (OCS:mapClass typ) "other")
      (OCS:geometryClassP typ))
)

(defun OCS:geometryClassP (typ)
  (member (strcase typ)
        (list "ACDBLINE" "ACDBARC" "ACDBCIRCLE" "ACDBELLIPSE" "ACDBSPLINE"
              "ACDBPOLYLINE" "ACDB2DPOLYLINE" "ACDB3DPOLYLINE" "ACDBPOINT"
              "ACDBHATCH" "ACDBSOLID" "ACDB3DSOLID" "ACDBFACE" "ACDBTRACE"
              "ACDBRAY" "ACDBXLINE" "ACDBREGION" "ACDBVIEWPORT" "ACDBMLINE"
              "ACDBRASTERIMAGE" "ACDBWIPEOUT" "ACDBOLE2FRAME" "ACDBPDFREFERENCE"))
)

;; 类型 → 分类（DXF/ObjectName 映射）
(defun OCS:mapClass (typ / clsName)
  (setq clsName (OCS:lower typ))
  (cond
    ((or (= clsName "acad_text")   (= clsName "acdbtext"))          "text")
    ((or (= clsName "acad_mtext")  (= clsName "acdbmtext"))         "mtext")
    ((or (= clsName "acad_attribute") (= clsName "acdbattribute"))  "attrib")
    ((or (= clsName "acad_attributereference") (= clsName "acdbattributereference")) "attrib")
    ((or (= clsName "acad_attributedefinition") (= clsName "acdbattributedefinition")) "attdef")
    ;; 日期：2026-10-13。类名含关键字不能证明支持原生接口，天正标注会误报 TextOverride。
    ((member clsName (list "acdbaligneddimension" "acdbrotateddimension"
       "acdb2lineangulardimension" "acdb3pointangulardimension"
       "acdbdiametricdimension" "acdbradialdimension" "acdbradialdimensionlarge"
       "acdbarcdimension" "acdbordinatedimension" "acdbdimension"
       "acad_dimension")) "dim")
    ;; 专业对象名称含 Leader 不代表具备普通引线接口，必须匹配原生类名。
    ((member clsName (list "acdbmleader" "acad_mleader"))      "mleader")
    ((member clsName (list "acdbleader" "acad_leader"))       "leader")
    ((member clsName (list "acdbtable" "acad_table"))         "table")
    ((member clsName (list "acdbtolerance" "acad_tolerance")) "tolerance")
    ((or (= clsName "acad_blockreference") (= clsName "acdbblockreference")) "blockref")
    (T "other")
  )
)

;;; ---------------------------------------------------------------------
;;; 各宿主“读”：收集进计划（只读阶段）
;;; ---------------------------------------------------------------------

(defun OCS:collectTextHost (res doc e ctx handle typ)
  (setq res (OCS:putPair res "entities" (1+ (OCS:getVal res "entities" 0))))
  (OCS:lstAppend res "hosts"
    (list "kind" (OCS:mapClass typ) "obj" e "handle" handle "ctx" ctx "type" typ))
)

(defun OCS:collectAttrib (res doc e ctx handle typ / isAttdef)
  (setq res (OCS:putPair res "attribs" (1+ (OCS:getVal res "attribs" 0))))
  (setq res (OCS:lstAppend res "hosts"
              (list "kind" (if (OCS:strContains (OCS:lower typ) "definition") "attdef" "attrib")
                    "obj" e "handle" handle "ctx" ctx "type" typ)))
  res
)

(defun OCS:collectDim (res doc e ctx handle typ)
  (OCS:lstAppend res "hosts"
    (list "kind" "dim" "obj" e "handle" handle "ctx" ctx "type" typ))
)

(defun OCS:collectMLeader (res doc e ctx handle typ)
  (OCS:lstAppend res "hosts"
    (list "kind" "mleader" "obj" e "handle" handle "ctx" ctx "type" typ))
)

(defun OCS:collectLeader (res doc e ctx handle typ / ann)
  (setq ann (OCS:requireProp e 'Annotation))
  (if ann (OCS:visitEntity res doc ann ctx) res)
)

(defun OCS:collectTable (res doc e ctx handle typ)
  (OCS:lstAppend res "hosts"
    (list "kind" "table" "obj" e "handle" handle "ctx" ctx "type" typ))
)

(defun OCS:collectTolerance (res doc e ctx handle typ)
  (OCS:lstAppend res "hosts"
    (list "kind" "tolerance" "obj" e "handle" handle "ctx" ctx "type" typ))
)

;; 块引用：额外处理属性实例（GetAttributes / GetConstantAttributes）
(defun OCS:collectBlockRef (res doc e ctx handle typ / ent data reason)
  ;; 日期：2026-10-14。原图 D5 可解析句柄但 entget 返回 nil，导出 DXF 中没有该实体。
  ;; 只对明确空结果跳过；接口异常仍由 mustCall 保留原始错误并停止写入。
  (setq ent (OCS:mustCall 'handent (list handle)))
  (if ent (setq data (OCS:mustCall 'entget (list ent))))
  (if data
    (OCS:collectReadableBlockRef res doc e ctx handle typ)
    (progn
      (setq reason (if ent "ENTGET_RETURNED_NIL" "HANDLE_NOT_RESOLVED"))
      (OCS:trace "BLOCKREF_SKIPPED" (list "handle" handle "type" typ "context" ctx
        "scan" *OCS:ScanContext* "reason" reason "activeXProbes" "disabled"))
      (setq res (OCS:putPair res "unknown" (1+ (OCS:getVal res "unknown" 0))))
      (OCS:lstAppend res "skipped" (list "UNREADABLE_BLOCK_REFERENCE" handle
        (strcat typ "@" (OCS:ctxStr ctx) ":" reason)))))
)

(defun OCS:collectReadableBlockRef (res doc e ctx handle typ / blk name has attrs a meth label key cached isXref)
  (setq name (OCS:blockRefName e ctx handle typ))
  (setq label (strcat "读取块引用 " name " [" handle "]"))
  (OCS:setStage label)
  (setq key (strcase name))
  (setq cached (if (equal *OCS:ConversionMode* 'fast) (assoc key *OCS:BlockCache*)))
  (if cached
    (setq isXref (cdr cached))
    (progn
      (setq blk (OCS:mustCall 'vla-Item (list
        (if (and (equal *OCS:ConversionMode* 'fast) *OCS:ScanBlocksCollection*)
          *OCS:ScanBlocksCollection* (OCS:requireProp doc 'Blocks)) name)))
      (setq isXref (or (OCS:boolProp blk 'IsXRef) (OCS:strContains name "|")))
      (if (equal *OCS:ConversionMode* 'fast)
        (setq *OCS:BlockCache* (cons (cons key isXref) *OCS:BlockCache*)))))
  (if (not isXref)
    (progn
      ;; fast 的 visitEntity 已确认本实例 HasAttributes，普通属性仍逐实例读取。
      (setq has (if (equal *OCS:ConversionMode* 'fast) T (OCS:boolProp e 'HasAttributes)))
      (if has
        (foreach meth (if (and (equal *OCS:ConversionMode* 'fast) (member key *OCS:ConstantBlocks*))
                        (list 'vla-GetAttributes) (list 'vla-GetAttributes 'vla-GetConstantAttributes))
          (OCS:setStage (strcat label " / " (vl-symbol-name meth)))
          (setq attrs (OCS:variantToList (OCS:mustCall meth (list e))))
          (foreach a attrs (setq res (OCS:visitEntity res doc a ctx)))
          (if (and (equal *OCS:ConversionMode* 'fast) (equal meth 'vla-GetConstantAttributes))
            (setq *OCS:ConstantBlocks* (cons key *OCS:ConstantBlocks*)))))
    )
  )
  res
)

;;; 日期：2026-10-14。块名称读取失败时仅补充只读证据，保留原始错误及停止写入行为。
(defun OCS:blockRefName (e ctx handle typ / result message diag)
  (setq result (OCS:tracedCall 'vla-get-Name (list e)))
  (if (vl-catch-all-error-p result)
    (progn
      (setq message (strcat "vla-get-Name：" (vl-catch-all-error-message result)))
      (if *OCS:TraceActive*
        (progn
          (setq diag (vl-catch-all-apply 'OCS:blockRefDiagnostic (list e ctx handle typ message)))
          (if (vl-catch-all-error-p diag)
            (OCS:trace "BLOCKREF_DIAG_ERROR" (list "handle" handle "originalError" message
              "diagnosticError" (vl-catch-all-error-message diag))))))
      (OCS:fail message)))
  result
)

;; 每项探测独立捕获异常；nil 与接口错误分别记录，诊断不会调用必需数据读取包装。
(defun OCS:diagProbe (label fn args / result)
  (OCS:trace "BLOCKREF_DIAG_PROBE_BEGIN" (list "probe" label "function" (vl-symbol-name fn)))
  (setq result (vl-catch-all-apply fn args))
  (if (vl-catch-all-error-p result)
    (progn
      (OCS:trace "BLOCKREF_DIAG_PROBE" (list "probe" label "function" (vl-symbol-name fn)
        "status" "error" "error" (vl-catch-all-error-message result)))
      nil)
    (progn
      (OCS:trace "BLOCKREF_DIAG_PROBE" (list "probe" label "function" (vl-symbol-name fn)
        "status" (if (null result) "nil" "ok")
        "value" (cond ((equal (type result) 'VLA-OBJECT) "<VLA-OBJECT>")
                      ((equal (type result) 'ENAME) "<ENAME>") (T result))))
      result))
)

;; 保留身份、所属关系、块名和子类标记；不展开几何、文字内容或整张图纸。
(defun OCS:diagDxfSummary (data / rows pair)
  (foreach pair data
    (if (member (car pair) (list 0 2 5 8 66 67 70 100 102 330 340 350 360 410))
      (setq rows (cons (list (car pair)
        (if (equal (type (cdr pair)) 'ENAME) "<ENAME>" (vl-prin1-to-string (cdr pair)))) rows))))
  (reverse rows)
)

(defun OCS:diagEntityData (label ent / data result)
  (if ent
    (progn
      (OCS:trace "BLOCKREF_DIAG_DXF_BEGIN" (list "probe" label "function" "entget"))
      (setq result (vl-catch-all-apply 'entget (list ent)))
      (if (vl-catch-all-error-p result)
        (OCS:trace "BLOCKREF_DIAG_DXF" (list "probe" label "status" "error"
          "error" (vl-catch-all-error-message result)))
        (progn
          (setq data result)
          (OCS:trace "BLOCKREF_DIAG_DXF" (list "probe" label "status" (if data "ok" "nil")
            "pairCount" (length data) "fields" (OCS:diagDxfSummary data))))))
    (OCS:trace "BLOCKREF_DIAG_DXF" (list "probe" label "status" "unavailable")))
  data
)

(defun OCS:blockRefDiagnostic (e ctx handle typ message / viaHandle data)
  (OCS:trace "BLOCKREF_DIAG_BEGIN" (list "diagnostics" *OCS:DiagnosticsVersion*
    "handle" handle "type" typ "context" ctx "scan" *OCS:ScanContext* "originalError" message
    "mode" "DXF_ONLY" "activeXProbes" "disabled"))
  ;; 日期：2026-10-14。原生 CAD 闪退反馈后撤除对象重建、属性复探及所属记录遍历。
  (setq viaHandle (OCS:diagProbe "entity.byHandle" 'handent (list handle)))
  (setq data (OCS:diagEntityData "entity.byHandle" viaHandle))
  (OCS:trace "BLOCKREF_DIAG_IDENTITY" (list "handleResolved" (if viaHandle T nil)
    "dxfReadable" (if data T nil) "dxfHandle" (OCS:assocd 5 data nil) "dxfBlockName" (OCS:assocd 2 data nil)))
  (OCS:trace "BLOCKREF_DIAG_END" (list "handle" handle "originalError" message "readOnly" T))
  nil
)

;;; =====================================================================
;;; 安全 COM 访问
;;; =====================================================================

(defun OCS:safeProp (obj prop / r)
  (if (null obj) nil
    (progn
      (setq r (vl-catch-all-apply (read (strcat "vla-get-" (vl-symbol-name prop))) (list obj)))
      (if (vl-catch-all-error-p r)
        (progn
          (OCS:trace "OPTIONAL_PROPERTY_ERROR" (list (vl-symbol-name prop) (vl-catch-all-error-message r)))
          nil)
        r)
    )
  )
)

(defun OCS:safeMethod (obj meth args / r)
  (if (null obj) (cons "error" "nil object")
    (progn
      (setq r (vl-catch-all-apply (read (strcat "vla-" (vl-symbol-name meth))) (cons obj args)))
      (if (vl-catch-all-error-p r)
        (cons "error" (vl-catch-all-error-message r))
        r
      )
    )
  )
)

;; 空 SAFEARRAY 是合法返回值，但直接转列表可报 ActiveX 无效索引。
;; 仅在成功读取各维边界后判空；真实读取错误不得伪装成没有属性。
(defun OCS:safeArrayToList (value / dims dim lo hi empty)
  (setq dims (OCS:mustCall 'vlax-safearray-get-dim (list value)))
  (if (or (not (numberp dims)) (< dims 1) (/= dims (fix dims)))
    (OCS:fail "SAFEARRAY 维数无效"))
  (setq dim 1 empty nil)
  (while (<= dim dims)
    (setq lo (OCS:mustCall 'vlax-safearray-get-l-bound (list value dim))
          hi (OCS:mustCall 'vlax-safearray-get-u-bound (list value dim)))
    (if (or (not (numberp lo)) (not (numberp hi)))
      (OCS:fail "SAFEARRAY 上下界无效"))
    (if (< hi lo) (setq empty T))
    (setq dim (1+ dim)))
  (if empty nil (OCS:mustCall 'vlax-safearray->list (list value)))
)

;; Variant/SafeArray 解包（64 位 ObjectID 不转 32 位整数）
(defun OCS:variantToList (v / r)
  (cond
    ((null v) nil)
    ((listp v) v)
    ((equal (type v) 'VARIANT) (OCS:variantToList (OCS:mustCall 'vlax-variant-value (list v))))
    ((equal (type v) 'SAFEARRAY) (OCS:safeArrayToList v))
    (T (list v))
  )
)

;;; =====================================================================
;;; 修改计划 OCS:BuildPlan
;;; =====================================================================

(defun OCS:BuildPlan ( / plan styles hosts targets host data new scan partial item protectedCells fieldEdits
                        *OCS:CompactScan* *OCS:CompactReadCount*)
  ;; 日期：2026-11-04。紧凑日志仅在只读计划阶段生效，写入及写后读回仍记录接口明细。
  (setq *OCS:CompactScan* (equal *OCS:ConversionMode* 'fast) *OCS:CompactReadCount* 0)
  (if *OCS:ConversionMode* (OCS:timerPhase "读取文字样式"))
  (setq styles (OCS:CollectStyles))
  (if (equal *OCS:ConversionMode* 'fast) (OCS:timerPhase "过滤局部字体候选"))
  (setq hosts (if (not (equal *OCS:ConversionMode* 'styles)) (OCS:CollectHosts))
        targets nil protectedCells nil)
  (if (equal *OCS:ConversionMode* 'fast) (OCS:timerPhase "读取候选并生成计划"))
  (if (OCS:hasError hosts) (OCS:fail (OCS:fmt (OCS:problemsOf hosts))))
  (foreach host (OCS:assocd "hosts" hosts nil)
    (OCS:setStage (strcat "读取宿主 " (OCS:assocd "type" host "?") " ["
                         (OCS:assocd "handle" host "?") "] " (OCS:ctxStr (OCS:assocd "ctx" host nil))))
    (setq data (OCS:ReadHost host))
    (if (OCS:assocd "error" data nil) (OCS:fail (OCS:assocd "error" data "")))
    (setq partial (OCS:assocd "partial" data nil))
    (foreach item (OCS:assocd "protectedCells" data nil)
      (setq item (OCS:putPair item "handle" (OCS:assocd "handle" host "?")))
      (setq protectedCells (cons item protectedCells)))
    (if (not (OCS:assocd "skip" data nil))
      (progn
        (if (= (OCS:assocd "kind" data "") "table")
          (setq new data)
          (progn
            (setq scan (OCS:NormalizeFontRuns (OCS:assocd "text" data "") (OCS:fontTarget)))
            (if (OCS:assocd "issues" scan nil)
              (OCS:fail (strcat "内容解析失败：" (OCS:fmt (OCS:assocd "issues" scan nil)))))
            (setq new (OCS:putPair data "newText" (OCS:assocd "text" scan "")))
            (setq new (OCS:putPair new "changes" (OCS:assocd "changes" scan 0)))))
        (if (> (OCS:assocd "changes" new 0) 0)
          (if (OCS:assocd "protected" data nil)
            (setq partial (append partial (list "含字段的宿主保留原始字段关联，未改局部字体")))
            (progn
              (setq new (OCS:putPair new "before" (OCS:hostSnapshot (OCS:assocd "obj" host nil))))
              (setq new (OCS:putPair new "host" host))
              (setq targets (cons new targets)))))))
    (foreach item partial
      (setq hosts (OCS:putPair hosts "unknown" (1+ (OCS:assocd "unknown" hosts 0))))
      (setq hosts (OCS:lstAppend hosts "skipped" (list "PROTECTED_CONTENT" (OCS:assocd "handle" host "?") item)))))
  (setq fieldEdits (OCS:planFieldFontEdits (reverse protectedCells)))
  (if *OCS:CompactScan*
    (progn
      (setq hosts (OCS:putPair hosts "compactReads" *OCS:CompactReadCount*))
      (OCS:trace "SCAN_SUMMARY" (list "compactReads" *OCS:CompactReadCount*
        "hosts" (length (OCS:assocd "hosts" hosts nil)) "targets" (length targets)))))
  (list "styles" (OCS:assocd "normal" styles nil) "shape" (OCS:assocd "shape" styles nil)
        "xrefStyle" (OCS:assocd "xref" styles nil) "hosts" (OCS:assocd "hosts" hosts nil)
        "stats" hosts "targets" (reverse targets) "protectedCells" (reverse protectedCells)
        "fieldEdits" fieldEdits)
)

;;; =====================================================================
;;; 应用样式修改 OCS:ApplyStyle
;;; =====================================================================

(defun OCS:ApplyStyle (doc st / name ent obj font before after result bold italic expected state)
  (setq name (OCS:assocd "name" st "") ent (tblobjname "STYLE" name))
  (if (not ent)
    (list "ok" nil "name" name "error" "STYLE 记录未找到")
    (progn
      (setq obj (vlax-ename->vla-object ent) font (OCS:getStyleFont obj)
            bold (OCS:assocd "bold" font :vlax-false) italic (OCS:assocd "italic" font :vlax-false)
            before (OCS:styleSnapshot ent))
      (setq result (OCS:writeSongFont obj (OCS:assocd "font" *OCS:Plan* nil) bold italic))
      (if (not (OCS:assocd "ok" result nil))
        (list "ok" nil "name" name "error" (OCS:assocd "error" result "宋体写入失败"))
        (progn
          (setq expected (OCS:assocd "state" result nil))
          (setq result (OCS:checkBigFontEmpty ent name))
          (if (OCS:errp result)
            (list "ok" nil "name" name "error" (strcat "大字体清空失败：" (OCS:errmsg result)))
            (progn
              (setq after (OCS:styleSnapshot (tblobjname "STYLE" name)))
              (setq state (OCS:fontState obj "style-after-check"))
              (cond
                ((not (OCS:fontStateStable expected state))
                 (list "ok" nil "name" name "error" "样式只读复核后宋体绑定或粗斜体不匹配"))
                ((not (OCS:styleReadbackOk before after))
                 (list "ok" nil "name" name "error" "样式读回校验失败（非字体参数被改变）"))
                (T (list "ok" T "name" name "before" before "after" after "fontExpected" state)))))))))
)

(defun OCS:getStyleFont (obj / family bold italic charset pitch)
  (OCS:mustCall 'vla-GetFont (list obj 'family 'bold 'italic 'charset 'pitch))
  (list "family" family "bold" bold "italic" italic "charSet" charset "pitchFamily" pitch)
)

(defun OCS:styleIsTarget (ent / font state)
  (setq state (OCS:fontState (vlax-ename->vla-object ent) "target-check")
        font (OCS:assocd "font" state nil))
  (and (OCS:fontStateMatches state (OCS:assocd "bold" font nil) (OCS:assocd "italic" font nil))
       (= (OCS:assocd "dxf4" state "") "")
       (not (OCS:errp (OCS:checkBigFontEmpty ent (OCS:assocd 2 (entget ent) "")))))
)

(defun OCS:writeCall (fn args / r)
  (if (and *OCS:UndoMark* (not (OCS:undoGroupActiveP (OCS:logVar "UNDOCTL"))))
    (progn
      (OCS:trace "UNDO_UNSAFE" (list "stage" *OCS:Stage* "undoctl" (OCS:logVar "UNDOCTL")))
      (OCS:fail "本次撤销分组已失效，已停止继续写入；不会自动撤销之前的操作")))
  (setq r (OCS:tracedCall fn args))
  (if (and *OCS:UndoMark* (not (vl-catch-all-error-p r))
           (or (not (member fn '(entmod entmake))) r))
    (setq *OCS:Wrote* T))
  (if *OCS:UndoDiagActive* (OCS:undoDiagSafe 'OCS:undoDiagWrite (list fn args r)))
  r
)

(defun OCS:styleTargetFontFile (doc / f)
  (setq f (OCS:getVal (OCS:getVal *OCS:Plan* "font" nil) "fontFile" nil))
  (if (OCS:consp f) (car f) f)
)

;; 样式非字体参数快照（40/41/50/70/71 + 未知组码计数）
(defun OCS:styleSnapshot (ent / e out)
  (if (not ent) nil
    (progn
      (setq e (entget ent))
      (list
        "h"     (OCS:assocd 5 e "")
        "name"  (OCS:assocd 2 e "")
        "dxf40"    (OCS:assocd 40 e nil)
        "dxf41"    (OCS:assocd 41 e nil)
        "dxf50"    (OCS:assocd 50 e nil)
        "dxf70"    (OCS:assocd 70 e nil)
        "dxf71"    (OCS:assocd 71 e nil)
        "dxf1071"  (OCS:assocd 1071 e nil)
        "xdata" (OCS:nonFontXdata (entget ent '("*")))
      )
    )
  )
)

(defun OCS:xdataKeys (e / keys pair)
  (setq keys nil)
  (foreach pair e
    (if (and (OCS:consp pair) (numberp (car pair)) (>= (car pair) 1000))
      (setq keys (cons (car pair) keys))
    )
  )
  keys
)

(defun OCS:styleReadbackOk (before after / ok key)
  (setq ok T)
  (foreach key (list "name" "dxf40" "dxf41" "dxf50" "dxf70" "dxf71" "xdata")
    (if (not (equal (OCS:assocd key before nil) (OCS:assocd key after nil) 1e-9))
      (setq ok nil)
    )
  )
  ok
)

;; 日期：2026-10-13。只读检查同时覆盖 DXF 和 COM，缺失组码也不能跳过 COM。
(defun OCS:checkBigFontEmpty (ent name / dxf com)
  (setq dxf (OCS:assocd 4 (entget ent) "")
        com (OCS:requireProp (vlax-ename->vla-object ent) 'BigFontFile))
  (OCS:trace "BIGFONT_CHECK" (list "style" name "dxf4" dxf "com" com))
  (if (and (equal dxf "") (equal com "")) T
    (cons "error" (strcat "大字体读回非空或不一致：" (OCS:fmt (list dxf com)))))
)

;; 仅在设置宋体之前调用；空值不执行 entmod，保留所有应用的 XData。
(defun OCS:clearBigFont (ent name / e r dxf com)
  (setq e (entget ent '("*")) dxf (OCS:assocd 4 e "")
        com (OCS:requireProp (vlax-ename->vla-object ent) 'BigFontFile))
  (OCS:trace "BIGFONT_CLEAR" (list "style" name "dxf4" dxf "com" com
    "action" (if (and (equal dxf "") (equal com "")) "skip-empty" "entmod-before-font")))
  (if (and (equal dxf "") (equal com "")) T
    (progn
      (setq r (OCS:substDxf4 "" e))
      (if (OCS:errp r) r (OCS:checkBigFontEmpty ent name))))
)

;;; =====================================================================
;;; 宿主读写 OCS:ReadHost / OCS:WriteHost
;;; =====================================================================

;; 读取宿主内容与必须保留的数据 → plist
(defun OCS:ReadHost (host / kind e)
  (setq kind (OCS:assocd "kind" host nil)
        e (OCS:assocd "obj" host nil))
  (cond
    ((or (equal kind "text") (equal kind "mtext"))
     (OCS:readTextLike host e))
    ((or (equal kind "attrib") (equal kind "attdef"))
     (OCS:readAttr host e))
    ((equal kind "dim")
     (OCS:readDim host e))
    ((equal kind "mleader")
     (OCS:readMLeader host e))
    ((equal kind "leader")
     (OCS:readLeader host e))
    ((equal kind "table")
     (OCS:readTable host e))
    ((equal kind "tolerance")
     (OCS:readTolerance host e))
    ((equal kind "blockref")
     (list "kind" kind "obj" e "skip" T))
    (T (list "kind" kind "obj" e "skip" T))
  )
)

;; TEXT/MTEXT：完整原始内容
(defun OCS:readTextLike (host e / kind data raw)
  (setq kind (OCS:assocd "kind" host nil))
  (setq data (OCS:readContent e kind 'TextString))
  (if (= kind "text")
    (OCS:putPair data "skip" T) ; TEXT 中的反斜杠是字面内容。
    (progn
      (setq raw (OCS:mustCall 'vla-FieldCode (list e)))
      (if (not (OCS:stringp raw)) (OCS:fail "FieldCode 未返回原始文本"))
      (setq data (OCS:putPair data "text" raw))
      (OCS:putPair data "protected" (or (OCS:assocd "protected" data nil) (OCS:containsField raw)))))
)

(defun OCS:readAttr (host e / kind mt data)
  (setq kind (OCS:assocd "kind" host nil) mt (OCS:boolProp e 'MTextAttribute))
  (setq data (OCS:readContent e kind (if mt 'MTextAttributeContent 'TextString)))
  (setq data (OCS:putPair data "multiline" mt))
  (if mt
    data
    (OCS:putPair data "skip" T))
)

(defun OCS:readDim (host e)
  (OCS:readContent e "dim" 'TextOverride)
)

(defun OCS:readMLeader (host e / content)
  (setq content (OCS:requireProp e 'ContentType))
  (cond
    ((= content 2) (OCS:readContent e "mleader" 'TextString))
    ((or (= content 0) (= content 1)) (list "kind" "mleader" "obj" e "skip" T))
    (T (OCS:fail "未知多重引线 ContentType")))
)

(defun OCS:readLeader (host e / ann)
  ;; 普通引线的关联注释对象
  (setq ann (OCS:leaderAnnotation e))
  (list "kind" "leader" "obj" e "annotation" ann)
)

(defun OCS:leaderAnnotation (e / r)
  (setq r (OCS:safeProp e 'Annotation))
  r
)

(defun OCS:readTable (host e / rows cols row col data cell edits partial changes protectedCells *OCS:TableContentCounts*)
  (setq rows (OCS:requireProp e 'Rows) cols (OCS:requireProp e 'Columns))
  (if (or (not (numberp rows)) (not (numberp cols)) (< rows 0) (< cols 0))
    (OCS:fail "表格行列数无效"))
  (setq *OCS:TableContentCounts* (OCS:tableContentInfo e rows cols))
  (setq row 0 edits nil partial nil changes 0 protectedCells nil)
  (while (< row rows)
    (setq col 0)
    (while (< col cols)
      (setq cell (OCS:tableReadCell e row col))
      (setq edits (append edits (OCS:assocd "edits" cell nil)))
      (setq partial (append partial (OCS:assocd "partial" cell nil)))
      (if (OCS:assocd "partial" cell nil)
        (setq protectedCells (cons (list "obj" e "row" row "col" col
          "reasons" (OCS:assocd "partial" cell nil)) protectedCells)))
      (setq changes (+ changes (OCS:assocd "changes" cell 0)))
      (setq col (1+ col)))
    (setq row (1+ row)))
  (list "kind" "table" "obj" e "rows" rows "cols" cols "edits" edits
        "changes" changes "partial" partial "protectedCells" (reverse protectedCells)
        "layout" (OCS:tableLayout e rows cols)
        "suppressed" (OCS:requireProp e 'RegenerateTableSuppressed))
)

(defun OCS:readTolerance (host e)
  (OCS:readContent e "tolerance" 'TextString)
)

;;; 写回宿主
(defun OCS:WriteHost (host data / kind e)
  (setq kind (OCS:assocd "kind" data (OCS:assocd "kind" host nil))
        e (OCS:assocd "obj" data (OCS:assocd "obj" host nil)))
  (cond
    ((or (equal kind "text") (equal kind "mtext"))
     (OCS:writeTextLike e data))
    ((or (equal kind "attrib") (equal kind "attdef"))
     (OCS:writeAttr e data))
    ((equal kind "dim")
     (OCS:writeDim e data))
    ((equal kind "mleader")
     (OCS:writeMLeader e data))
    ((equal kind "leader")
     (OCS:writeLeader e data))
    ((equal kind "table")
     (OCS:writeTable e data))
    ((equal kind "tolerance")
     (OCS:writeTolerance e data))
    (T (list "ok" nil "error" "未知宿主类型"))
  )
)

(defun OCS:writeTextLike (e data / txt r before)
  (setq txt (OCS:assocd "text" data nil))
  (if (null txt)
    (list "ok" nil "error" "无内容")
    (progn
      (setq before (OCS:assocd "before" data (OCS:hostSnapshot e)))
      (setq r (OCS:writeCall 'vla-put-TextString (list e txt)))
      (if (vl-catch-all-error-p r)
        (list "ok" nil "error" (vl-catch-all-error-message r))
        (OCS:verifyHost e before (list "text" txt))
      )
    )
  )
)

(defun OCS:writeAttr (e data / txt r before mt w r2)
  (setq txt (OCS:assocd "text" data nil))
  (if (null txt)
    (list "ok" nil "error" "无内容")
    (progn
      (setq before (OCS:assocd "before" data (OCS:hostSnapshot e)))
      (setq mt (OCS:safeProp e 'MTextAttribute))
      (if (equal mt :vlax-true)
        (progn
          (setq r (OCS:writeCall 'vla-put-MTextAttributeContent (list e txt)))
          (if (vl-catch-all-error-p r)
            (setq r (cons "error" (vl-catch-all-error-message r)))
            (progn
              ;; 多行属性：按可用接口更新显示
              (setq r2 (vl-catch-all-apply 'vla-UpdateMTextAttribute (list e)))
              (if (vl-catch-all-error-p r2)
                (setq r (cons "error" (strcat "UpdateMTextAttribute 失败：" (vl-catch-all-error-message r2))))
              )
            )
          )
        )
        (progn
          (setq r (OCS:writeCall 'vla-put-TextString (list e txt)))
          (if (vl-catch-all-error-p r)
            (setq r (cons "error" (vl-catch-all-error-message r)))
          )
        )
      )
      (if (OCS:errp r)
        (list "ok" nil "error" (OCS:errmsg r))
        (OCS:verifyHost e before (list "text" txt "property" (if (equal mt :vlax-true) 'MTextAttributeContent 'TextString)))
      )
    )
  )
)

(defun OCS:writeDim (e data / txt r before)
  (setq txt (OCS:assocd "text" data nil))
  (if (null txt)
    (list "ok" nil "error" "无内容")
    (progn
      (setq before (OCS:assocd "before" data (OCS:hostSnapshot e)))
      (setq r (OCS:writeCall 'vla-put-TextOverride (list e txt)))
      (if (vl-catch-all-error-p r)
        (list "ok" nil "error" (vl-catch-all-error-message r))
        (OCS:verifyHost e before (list "text" txt "property" 'TextOverride))
      )
    )
  )
)

(defun OCS:writeMLeader (e data / txt r before)
  (setq txt (OCS:assocd "text" data nil))
  (if (null txt)
    ;; 块内容：块内文字由块定义转换覆盖，无需改写
    (list "ok" T "skip" T)
    (progn
      (setq before (OCS:assocd "before" data (OCS:hostSnapshot e)))
      (setq r (OCS:writeCall 'vla-put-TextString (list e txt)))
      (if (vl-catch-all-error-p r)
        (list "ok" nil "error" (vl-catch-all-error-message r))
        (OCS:verifyHost e before (list "text" txt))
      )
    )
  )
)

(defun OCS:writeLeader (e data / ann r txt before)
  ;; 关联注释对象单独处理（可能为 TEXT/MTEXT/块）
  (setq ann (OCS:assocd "annotation" data nil))
  (if (null ann)
    (list "ok" T "skip" T)
    (progn
      (setq txt (OCS:assocd "text" data nil))
      (if (null txt)
        (list "ok" T "skip" T)
        (progn
          (setq before (OCS:hostSnapshot ann))
          (setq r (OCS:writeCall 'vla-put-TextString (list ann txt)))
          (if (vl-catch-all-error-p r)
            (list "ok" nil "error" (vl-catch-all-error-message r))
            (OCS:verifyHost ann before (list "text" txt))
          )
        )
      )
    )
  )
)

(defun OCS:writeTolerance (e data / txt r before)
  (setq txt (OCS:assocd "text" data nil))
  (if (null txt)
    (list "ok" T "skip" T)
    (progn
      (setq before (OCS:assocd "before" data (OCS:hostSnapshot e)))
      (setq r (OCS:writeCall 'vla-put-TextString (list e txt)))
      (if (vl-catch-all-error-p r)
        (list "ok" nil "error" (vl-catch-all-error-message r))
        (OCS:verifyHost e before (list "text" txt "property" 'TextString))
      )
    )
  )
)

;; 表格：保留数据语义（方案第 6、8 节）
;; - 临时抑制再生，结束时恢复
;; - 枚举行列与内容项（不假定只有 0 项）
;; - 字段/公式/数据链接不以显示值回写；仅普通文本参与字体指令替换
(defun OCS:writeTable (e data / r restore prev item)
  (setq prev (OCS:assocd "suppressed" data :vlax-false))
  (setq item (list "table" T "obj" e "value" prev))
  (setq *OCS:TempState* (cons item *OCS:TempState*))
  (setq r (OCS:writeCall 'vla-put-RegenerateTableSuppressed (list e :vlax-true)))
  (if (not (vl-catch-all-error-p r))
    (setq r (vl-catch-all-apply 'OCS:tableProcess
      (list e (OCS:assocd "rows" data 0) (OCS:assocd "cols" data 0) data))))
  (setq restore (OCS:writeCall 'vla-put-RegenerateTableSuppressed (list e prev)))
  (cond
    ((vl-catch-all-error-p r) (list "ok" nil "error" (OCS:errorText r)))
    ((or (vl-catch-all-error-p restore)
         (not (equal prev (OCS:requireProp e 'RegenerateTableSuppressed))))
     (list "ok" nil "error" "表格再生状态恢复失败"))
    ((not (equal (OCS:assocd "layout" data nil)
                 (OCS:tableLayout e (OCS:assocd "rows" data 0) (OCS:assocd "cols" data 0)) 1e-9))
     (list "ok" nil "error" "表格行高、列宽或合并关系变化"))
    ((not (equal (OCS:assocd "before" data nil) (OCS:hostSnapshot e) 1e-9))
     (list "ok" nil "error" "表格非字体参数变化"))
    (T r))
)

(defun OCS:tableProcess (e rows cols data / edit r count)
  (setq count 0)
  (foreach edit (OCS:assocd "edits" data nil)
    (OCS:TestFault "table-write")
    (if (not (OCS:tableEditMatches e edit nil))
      (OCS:fail "表格单元格内容、数据类型或格式在写入前变化"))
    (if (= (OCS:assocd "writeMode" edit "text") "format")
      (progn
        (setq r (OCS:writeCall 'vla-SetDataFormat (list e (OCS:assocd "row" edit 0)
          (OCS:assocd "col" edit 0) (OCS:assocd "content" edit 0)
          (OCS:assocd "formatAfter" edit ""))))
        (if (vl-catch-all-error-p r) (OCS:fail (vl-catch-all-error-message r))))
      (progn
        (setq r (OCS:tableSetText e (OCS:assocd "row" edit 0) (OCS:assocd "col" edit 0)
          (OCS:assocd "content" edit 0) (OCS:assocd "after" edit "")))
        (if (OCS:errp r) (OCS:fail (OCS:errmsg r)))))
    (OCS:trace "TABLE_FONT_WRITE" (list "handle" (OCS:requireProp e 'Handle)
      "row" (OCS:assocd "row" edit 0) "col" (OCS:assocd "col" edit 0)
      "content" (OCS:assocd "content" edit 0) "mode" (OCS:assocd "writeMode" edit "text")))
    (if (not (OCS:tableEditMatches e edit T))
      (OCS:fail "表格单元格内容、数据类型、数值或非字体格式变化"))
    (setq count (1+ count)))
  (list "ok" T "contents" count)
)

;; tableGetText 返回 (cons :error (list :code .. :msg ..))
(defun OCS:errmsgList (r / lst)
  (setq lst (OCS:errmsg r))
  (if (listp lst) lst (list "msg" lst))
)

(defun OCS:tableGetText (e row col content)
  (OCS:tracedCall 'vla-GetTextString (list e row col content))
)

(defun OCS:tableSetText (e row col content txt / r)
  (setq r (OCS:writeCall 'vla-SetTextString (list e row col content txt)))
  (cond ((vl-catch-all-error-p r) (cons "error" (vl-catch-all-error-message r)))
        ((not (equal txt (OCS:mustCall 'vla-GetTextString (list e row col content))))
         (cons "error" "表格文字读回不一致"))
        (T T))
)

(defun OCS:containsField (s)
  (and (OCS:strContains s "%<") (OCS:strContains s ">%"))
)

(defun OCS:fontTarget ()
  (OCS:getVal *OCS:Plan* "font"
    (list "family" "SimSun" "charSet" 134 "pitchFamily" 22 "appendParams" T))
)

;; 宿主快照（写后校验：非字体字段必须一致）
(defun OCS:hostSnapshot (e / out prop value)
  (setq out nil)
  (foreach prop (list 'Height 'Width 'Rotation 'Layer 'Color 'StyleName 'TagString
                      'InsertionPoint 'TextAlignmentPoint 'Alignment 'AttachmentPoint
                      'Normal 'ObliqueAngle 'ScaleFactor 'TextHeight 'TextWidth 'TextRotation
                      'MTextBoundaryWidth 'LineSpacingFactor 'LineSpacingStyle 'DrawingDirection)
    (if (vlax-property-available-p e prop)
      (progn
        (setq value (OCS:normalValue (OCS:requireProp e prop)))
        (setq out (append out (list (vl-symbol-name prop) value))))))
  out
)

(defun OCS:verifyHost (e before expect / after ok prop data)
  (setq after (OCS:hostSnapshot e) ok (equal before after 1e-9))
  (setq prop (OCS:assocd "property" expect 'TextString))
  (if (not (equal (OCS:assocd "text" expect nil) (OCS:requireProp e prop))) (setq ok nil))
  (if ok (list "ok" T) (list "ok" nil "error" "文字或非字体参数读回不一致"))
)

;;; =====================================================================
;;; 图层临时解锁（方案第 7 节）
;;; 仅临时解锁确有需要的本图图层，完成/异常时恢复；
;;; 关闭、冻结状态保持不动；外参图层保持原状。
;;; =====================================================================

(defun OCS:lockLayersNeeded ( / doc layers target name lay seen)
  (setq doc (OCS:activeDoc) layers (vla-get-Layers doc) seen nil)
  (foreach target (OCS:assocd "targets" *OCS:Plan* nil)
    (setq name (OCS:requireProp (OCS:assocd "obj" target nil) 'Layer))
    (if (OCS:isXrefLayer name) (OCS:fail "拒绝修改外参图层上的宿主"))
    (if (not (member name seen))
      (progn
        (setq seen (cons name seen) lay (OCS:mustCall 'vla-Item (list layers name)))
        (if (OCS:boolProp lay 'Lock)
          (setq *OCS:TempState* (cons (list "layer" name "obj" lay "value" :vlax-true) *OCS:TempState*))))))
  *OCS:TempState*
)

(defun OCS:isXrefLayer (name)
  (OCS:strContains name "|")
)

(defun OCS:unlockTempLayers ( / item obj r)
  (foreach item *OCS:TempState*
    (if (= (car item) "layer")
      (progn
        (setq obj (OCS:assocd "obj" item nil))
        (setq r (OCS:writeCall 'vla-put-Lock (list obj :vlax-false)))
        (if (or (vl-catch-all-error-p r) (OCS:boolProp obj 'Lock))
          (OCS:fail "无法临时解锁目标文字图层")))))
)

(defun OCS:restoreTempLayers ( / item)
  (foreach item *OCS:TempState*
    (if (and (OCS:consp item) (equal (car item) "layer"))
      (OCS:writeCall 'vla-put-Lock (list (OCS:assocd "obj" item nil) :vlax-true))
    )
  )
)

;;; =====================================================================
;;; 报告构造辅助
;;; =====================================================================

(defun OCS:makeReport (status)
  ;; 扁平 plist (K V K V ...)，全项目统一；getVal/assocd/putPair/reportSet 已改为扁平实现
  (list "status" (if status status "进行中")
        "errors" 0
        "errorDetail" nil
        "uncovered" 0
        "uncoveredDetail" nil
        "recoverFailed" 0
        "stylesScanned" 0 "stylesModified" 0 "stylesXref" 0 "stylesShape" 0
        "hostsScanned" 0 "fontRunsChanged" 0 "attribs" 0 "tableContents" 0
        "blocks" 0 "xrefBlocks" 0 "displayBlocks" 0 "nonTextExcluded" 0
        "tableProtectedPassed" 0 "tableProtectedMismatch" 0 "tableProtectedUnknown" 0
        "dwg" (getvar "DWGPREFIX")
        "cadver" (getvar "ACADVER")
        "family" "SimSun")
)

(defun OCS:appendError (report where msg / errs detail)
  (OCS:trace "ERROR" (list where msg))
  (setq errs  (1+ (OCS:assocd "errors" report 0))
        detail (append (OCS:assocd "errorDetail" report nil)
                       (list (list where msg))))
  (OCS:reportSet report
    (list (cons "errors" errs) (cons "errorDetail" detail))
  )
)

(defun OCS:appendErrors (report msgs / errs detail m)
  (setq errs (+ (OCS:assocd "errors" report 0) (length msgs))
        detail (OCS:assocd "errorDetail" report nil))
  (foreach m msgs
    (setq detail (append detail (list (list "PREFLIGHT" m))))
  )
  (OCS:reportSet report
    (list (cons "errors" errs) (cons "errorDetail" detail))
  )
)

;; 用新值替换 plist 中已存在的键（不产生重复键）
(defun OCS:reportSet (report pairs / pair)
  (foreach pair pairs
    (setq report (OCS:putPair report (car pair) (cdr pair))))
  report
)

(defun OCS:problemsOf (res / out item)
  (setq out nil)
  (foreach item res
    (if (and (OCS:consp item) (equal (car item) "problem")
             (OCS:consp (cdr item)) (equal (cadr item) "error"))
      (setq out (append out (list (caddr item))))
    )
  )
  ;; 字体解析中的问题
  (foreach item (OCS:getVal res "font" nil)
    (if (and (OCS:consp item) (equal (car item) "problem")
             (OCS:consp (cdr item)) (equal (cadr item) "error"))
      (setq out (append out (list (caddr item))))
    )
  )
  out
)

;;; =====================================================================
;;; 再生与读回 OCS:VerifyDrawing
;;; =====================================================================

(defun OCS:VerifyDrawing ( / doc r)
  (setq doc (OCS:activeDoc))
  (if (not doc)
    (list "ok" nil "error" "无法获取活动文档")
    (progn
      (if *OCS:ConversionMode* (OCS:timerPhase "最终全视口再生"))
      (OCS:trace "REGEN_BEGIN" "final")
      (OCS:logFlush)
      (setq r (vl-catch-all-apply 'vla-Regen (list doc 1))) ; acAllViewports
      (OCS:trace "REGEN_END" (list "final" (if (vl-catch-all-error-p r) (vl-catch-all-error-message r) "ok")))
      (OCS:logFlush)
      (if *OCS:ConversionMode* (OCS:timerPhase "再生后读回校验"))
      (if (vl-catch-all-error-p r)
        (progn (setq *OCS:IsolationFatal* T)
          (list "ok" nil "error" (strcat "再生失败：" (vl-catch-all-error-message r))))
        (progn
          (setq r (OCS:readbackProbe))
          (if (OCS:assocd "ok" r nil) (setq r (OCS:readbackStyles))
            (setq *OCS:IsolationFatal* T))
          (if (OCS:assocd "ok" r nil) (OCS:readbackHosts) r))
      )
    )
  )
)

;; 日期：2026-11-04。试写与正式样式共用最终再生，清理临时样式后继续正式读回。
(defun OCS:readbackProbe ( / expected ent ok)
  (if *OCS:ProbeRegenPending*
    (progn
      (setq expected (OCS:assocd "probeExpected" (OCS:assocd "font" *OCS:Plan* nil) nil)
            ent (if *OCS:ProbeStyle* (tblobjname "STYLE" *OCS:ProbeStyle*)))
      (setq ok (and expected ent
        (OCS:fontStateStable expected (OCS:fontState (vlax-ename->vla-object ent) "probe-after-regen"))))
      (setq *OCS:ProbeRegenPending* nil)
      (cond
        ((not (OCS:restoreTempState)) (list "ok" nil "error" "临时字体样式清理失败"))
        ((not ok) (list "ok" nil "error" "临时样式再生后宋体绑定读回不匹配"))
        (T (list "ok" T))))
    (list "ok" T))
)

;; 样式读回：字体族为宋体、大字体为空、原参数一致
(defun OCS:readbackStyles ( / ok details st ent e expected count)
  (setq ok T details nil)
  (foreach st (OCS:assocd "styles" *OCS:Plan* nil)
    (setq count (length details))
    (setq ent (tblobjname "STYLE" (OCS:assocd "name" st "")))
    (if ent
      (progn
        (setq e (entget ent))
        (if (not (OCS:styleIsTarget ent))
          (progn (setq ok nil)
                 (setq details (append details (list (list "FONT_NOT_SIMSUN" (OCS:assocd 2 e "")))))))
        (setq expected (OCS:assocd "fontExpected" st nil))
        (if (and expected (not (OCS:fontStateStable expected
                               (OCS:fontState (vlax-ename->vla-object ent) "style-after-regen"))))
          (progn (setq ok nil)
                 (setq details (append details (list (list "FONT_BINDING_CHANGED" (OCS:assocd 2 e "")))))))
        (if (/= "" (OCS:assocd 4 e ""))
          (progn (setq ok nil)
                 (setq details (append details
                   (list (list "BIGFONT_NOT_EMPTY" (OCS:assocd 2 e "")))))))
        (if (OCS:assocd "before" st nil)
          (if (not (OCS:styleReadbackOk (OCS:assocd "before" st nil)
                                         (OCS:styleSnapshot ent)))
            (progn (setq ok nil)
                   (setq details (append details
                     (list (list "PARAM_CHANGED" (OCS:assocd 2 e "")))))))
        )
      )
      (progn (setq ok nil)
             (setq details (append details
               (list (list "STYLE_MISSING" (OCS:assocd "name" st ""))))))
    )
    (if (> (length details) count)
      (OCS:unitFailure "STYLE" (OCS:assocd "name" st "") "样式再生后字体或非字体参数校验失败"))
  )
  (list "ok" ok "details" details "error" (if ok nil (OCS:fmt details)))
)

;;; =====================================================================
;;; 回滚 OCS:Rollback（仅回滚本次操作）
;;; 回滚只作用于本次命令建立的 Undo 分组：结束分组后执行一次撤销，
;;; 绝不无条件 UNDO Back 撤销用户上一条命令。
;;; =====================================================================

(defun OCS:Rollback ( / r ok changed undoOk)
  (OCS:trace "ROLLBACK_BEGIN" (list "undoMark" *OCS:UndoMark* "wrote" *OCS:Wrote*))
  (setq *OCS:ProbeRegenPending* nil)
  (setq changed (and *OCS:UndoMark* *OCS:Wrote*))
  (setq ok (OCS:restoreTempState))
  (if (not (OCS:endUndoGroup))
    nil ; 未能关闭本次分组时，绝不向用户历史发出 U。
    (progn
      (if changed
        (if *OCS:UndoAttempted* (setq ok nil)
          (progn
            (setq *OCS:UndoAttempted* T)
            (setq r (vl-catch-all-apply 'command-s (list "_.U")))
            (if (vl-catch-all-error-p r) (setq ok nil) (setq undoOk T)))))
      (if (not (OCS:restoreTempState)) (setq ok nil))
      (if undoOk (OCS:rollbackRefresh))
      (if (not (OCS:rollbackReadbackOk)) (setq ok nil))
      (if (not (OCS:isolationBaselineOk)) (setq ok nil))
      (OCS:trace "ROLLBACK_END" (list "ok" ok "undoAttempted" *OCS:UndoAttempted*))
      (setq *OCS:Wrote* nil)
      ok))
)

;; 日期：2026-11-05。内部 U 不触发运行结束后的撤销监视，必须自行刷新已恢复的数据。
(defun OCS:rollbackRefresh ( / r)
  (setq r (vl-catch-all-apply 'vla-Regen (list (OCS:activeDoc) 1)))
  (OCS:trace "ROLLBACK_REFRESH" (list "ok" (not (vl-catch-all-error-p r))
    "error" (if (vl-catch-all-error-p r) (vl-catch-all-error-message r) nil)))
  (if (vl-catch-all-error-p r)
    (princ "\n回滚后的显示刷新失败，请输入 REGENALL，并提供 YJSTLOG 日志。"))
)

;; 回滚后读回：本次计划中的样式不得残留空大字体之外的转换痕迹
(defun OCS:rollbackReadbackOk ( / ok st ent e target host data edit)
  (setq ok T)
  (foreach st (OCS:assocd "styles" *OCS:Plan* nil)
    (setq ent (tblobjname "STYLE" (OCS:assocd "name" st "")))
    (if (not ent) (setq ok nil)
      (progn
        (setq e (entget ent))
        (if (or (not (equal (OCS:assocd 3 e "") (OCS:assocd "fontFileBefore" st "")))
                (not (equal (OCS:assocd 4 e "") (OCS:assocd "bigFontBefore" st "")))
                (not (equal (OCS:assocd "fontBefore" st nil) (OCS:getStyleFont (vlax-ename->vla-object ent))))
                (not (OCS:styleReadbackOk (OCS:assocd "before" st nil) (OCS:styleSnapshot ent))))
          (setq ok nil)))))
  (foreach target (OCS:assocd "targets" *OCS:Plan* nil)
    (setq e (OCS:assocd "obj" target nil))
    (if (not (equal (OCS:assocd "before" target nil) (OCS:hostSnapshot e) 1e-9)) (setq ok nil))
    (if (= (OCS:assocd "kind" target "") "table")
      (progn
        (foreach edit (OCS:assocd "edits" target nil)
          (if (not (OCS:tableEditMatches e edit nil)) (setq ok nil)))
        (if (not (equal (OCS:assocd "layout" target nil)
              (OCS:tableLayout e (OCS:assocd "rows" target 0) (OCS:assocd "cols" target 0)) 1e-9)) (setq ok nil)))
      (if (not (equal (OCS:assocd "text" target "")
            (OCS:assocd "text" (OCS:ReadHost (OCS:assocd "host" target nil)) ""))) (setq ok nil))))
  (foreach edit (OCS:assocd "fieldEdits" *OCS:Plan* nil)
    (if (not (equal (OCS:assocd "before" edit nil)
                    (entget (OCS:assocd "ent" edit nil))))
      (setq ok nil))
    (if (not (equal (OCS:assocd "childBefore" edit nil)
                    (entget (OCS:assocd "childEnt" edit nil))))
      (setq ok nil)))
  ok
)

(defun OCS:endUndoGroup ( / r before after ok)
  (if (not *OCS:UndoMark*) T
    (progn
      (setq before (OCS:logVar "UNDOCTL"))
      (if (not (OCS:undoGroupActiveP before))
        (progn
          (OCS:trace "UNDO_UNSAFE" (list "stage" "end" "undoctl" before))
          nil)
        (progn
          (setq r (vl-catch-all-apply 'command-s (list "_.UNDO" "_End"))
                after (OCS:logVar "UNDOCTL")
                ok (and (not (vl-catch-all-error-p r)) (OCS:undoAllP after)
                        (= 0 (logand after 8))))
          (OCS:trace "UNDO_END" (list "before" before "after" after "ok" ok
            "error" (if (vl-catch-all-error-p r) (vl-catch-all-error-message r) nil)))
          (if ok (setq *OCS:UndoMark* nil))
          ok))))
)

(defun OCS:restoreTempState ( / ok item obj r pending prop value)
  (setq ok T pending nil)
  (foreach item *OCS:TempState*
    (setq obj (OCS:assocd "obj" item nil))
    (setq prop (if (= (car item) "table") 'RegenerateTableSuppressed 'Lock))
    (setq value (OCS:assocd "value" item :vlax-true))
    (setq r (OCS:writeCall (read (strcat "vla-put-" (vl-symbol-name prop))) (list obj value)))
    (if (or (vl-catch-all-error-p r) (not (equal (OCS:safeProp obj prop) value)))
      (setq ok nil pending (cons item pending))))
  (setq *OCS:TempState* (reverse pending))
  (if (and *OCS:ProbeStyle* (not *OCS:ProbeRegenPending*))
    (progn
      (setq r (vl-catch-all-apply 'OCS:deleteStyleIfExists (list *OCS:ProbeStyle*)))
      (if (or (vl-catch-all-error-p r) (tblobjname "STYLE" *OCS:ProbeStyle*))
        (setq ok nil) (setq *OCS:ProbeStyle* nil))))
  ok
)

;;; =====================================================================
;;; 报告 OCS:Report
;;; =====================================================================

(defun OCS:Report (report / f d)
  (setq *OCS:LastReport* report)
  (setq *OCS:Report* report)
  ;; 中文命令行摘要
  (princ "\n")
  (princ (strcat "\n==== 一键统一宋体（YJST）===="))
  (princ (strcat "\n状态：" (OCS:assocd "status" report "?")))
  (princ (strcat "\n图纸：" (OCS:assocd "dwg" report "?")))
  (princ (strcat "\nCAD 版本：" (OCS:assocd "cadver" report "?")))
  (princ (strcat "\n目标字体族：" (OCS:assocd "family" report "SimSun")))
  (if (equal *OCS:ConversionMode* 'styles)
    (princ "\n本次仅处理本图文字样式，局部字体覆盖未检查。"))
  (if (equal *OCS:ConversionMode* 'fast)
    (princ (strcat "\n类型过滤跳过几何 " (itoa (OCS:assocd "geometrySkipped" report 0))
      " 个，单行文字按样式覆盖 " (itoa (OCS:assocd "styleText" report 0))
      " 个，兼容扫描回退 " (itoa (OCS:assocd "scanFallbacks" report 0)) " 个块。")))
  (if (equal *OCS:ConversionMode* 'fast)
    (princ (strcat "\nCAD 原生排除几何及单行文字 " (itoa (OCS:assocd "nativeFiltered" report 0))
      " 个，无属性块引用跳过 " (itoa (OCS:assocd "emptyBlockRefs" report 0)) " 个。")))
  (princ (strcat "\n扫描文字样式：" (itoa (OCS:assocd "stylesScanned" report 0))
                 "　修改：" (itoa (OCS:assocd "stylesModified" report 0))
                 "　外参依赖跳过：" (itoa (OCS:assocd "stylesXref" report 0))
                 "　形文件跳过：" (itoa (OCS:assocd "stylesShape" report 0))))
  (princ (strcat "\n扫描文字宿主：" (itoa (OCS:assocd "hostsScanned" report 0))
                 "　修改字体段：" (itoa (OCS:assocd "fontRunsChanged" report 0))
                 "　属性实例：" (itoa (OCS:assocd "attribs" report 0))
                 "　表格内容项：" (itoa (OCS:assocd "tableContents" report 0))))
  (if (> (OCS:assocd "fieldFontsChanged" report 0) 0)
    (princ (strcat "\n表格字段包装字体修改：" (itoa (OCS:assocd "fieldFontsChanged" report 0)))))
  (if (OCS:assocd "isolationVerified" report nil)
    (princ (strcat "\n异常及关联项目恢复：" (itoa (OCS:assocd "isolatedObjects" report 0))
      "；上列修改数量为最终保留结果，可按一次 Ctrl+Z 撤销。")))
  (if (OCS:assocd "retainedUnknown" report nil)
    (princ "\n恢复未通过校验，最终残留修改范围无法确认；上列数量不能作为成功修改依据。"))
  (princ (strcat "\n扫描块定义：" (itoa (OCS:assocd "blocks" report 0))
                 "　外参块跳过：" (itoa (OCS:assocd "xrefBlocks" report 0))
                 "　匿名显示块：" (itoa (OCS:assocd "displayBlocks" report 0))))
  (princ (strcat "\n未覆盖对象：" (itoa (OCS:assocd "uncovered" report 0))
                 "　错误：" (itoa (OCS:assocd "errors" report 0))
                 "　恢复失败：" (itoa (OCS:assocd "recoverFailed" report 0))))
  (if (> (OCS:assocd "nonTextExcluded" report 0) 0)
    (princ (strcat "\n不涉及字体的专业对象：" (itoa (OCS:assocd "nonTextExcluded" report 0)))))
  (if (OCS:assocd "tableProtectedChecked" report nil)
    (princ (strcat "\n受保护单元格只读核验：通过 " (itoa (OCS:assocd "tableProtectedPassed" report 0))
      "　不一致 " (itoa (OCS:assocd "tableProtectedMismatch" report 0))
      "　无法核验 " (itoa (OCS:assocd "tableProtectedUnknown" report 0)))))
  (if (> (OCS:assocd "tableDisplayMismatch" report 0) 0)
    (princ (strcat "\n表格显示文字仍有非宋体局部字体："
      (itoa (OCS:assocd "tableDisplayMismatch" report 0)))))
  (if (OCS:assocd "tchChecked" report nil)
    (princ (strcat "\n天正公开字体核验：通过 " (itoa (OCS:assocd "tchPassed" report 0))
      "　不一致 " (itoa (OCS:assocd "tchMismatch" report 0))
      "　无法核验 " (itoa (OCS:assocd "tchUnknown" report 0))
      "（仅公开样式与可读内容）")))
  (if (OCS:assocd "errorDetail" report nil)
    (progn
      (princ "\n错误明细：")
      (foreach d (OCS:assocd "errorDetail" report nil)
        (princ (strcat "\n  " (OCS:fmt d))))
    )
  )
  (princ "\n天正字体核查未执行；需要时输入 YJSTCHECK。未覆盖明细仅保留在日志中。")
  (princ (strcat "\n详细记录：*OCS:LastReport*"))
  (princ)
  report
)

(defun OCS:fmt (x / out i)
  (cond
    ((OCS:stringp x) x)
    ((numberp x) (rtos x 2 6))
    ((null x) "nil")
    ((listp x)
     (setq out "")
     (foreach i x
       (if (= out "") (setq out (OCS:fmt i))
         (setq out (strcat out " | " (OCS:fmt i)))))
     (strcat "(" out ")"))
    (T (vl-symbol-name x))
  )
)

;;; =====================================================================
;;; 用户命令 c:YJST：方案第 8 节流程
;;; =====================================================================

;;; 诊断命令 c:OCS_TEST：逐项跑预检步骤，精确定位哪一步挂了
(defun c:OCS_TEST ( / res acadObj undoctl doc ro font probs okv)
  (princ "\n==== OCS 预检分步诊断 ====")
  ;; 复刻 OCS:Preflight 每一步，逐步打印
  (setq res (list "ok" nil))
  (princ (strcat "\n[1] ACADVER = " (getvar "ACADVER")))
  (princ (strcat "\n[2] PRODUCT  = " (getvar "PRODUCT")))
  (princ (strcat "\n[3] LISPSYS  = " (vl-prin1-to-string (getvar "LISPSYS"))))
  (princ (strcat "\n[4] PLATFORM = " (getvar "PLATFORM")))
  (setq acadObj (vl-catch-all-apply 'vlax-get-acad-object nil))
  (if (vl-catch-all-error-p acadObj)
    (princ "\n[5] vlax-get-acad-object = ERROR: Visual LISP/ActiveX 不可用")
    (princ "\n[5] vlax-get-acad-object = OK")
  )
  (setq undoctl (getvar "UNDOCTL"))
  (princ (strcat "\n[6] UNDOCTL = " (itoa undoctl)))
  (if (= 0 (logand undoctl 1))
    (princ "\n[7] UNDO 检查 = 失败（撤销不可用）")
    (princ "\n[7] UNDO 检查 = OK")
  )
  (setq doc (vl-catch-all-apply 'vla-get-ActiveDocument (list acadObj)))
  (if (vl-catch-all-error-p doc)
    (princ "\n[8] ActiveDocument = ERROR")
    (progn
      (princ "\n[8] ActiveDocument = OK")
      (setq ro (vl-catch-all-apply 'vla-get-ReadOnly (list doc)))
      (if (vl-catch-all-error-p ro)
        (princ "\n[9] ReadOnly = ERROR（接口可能不存在）")
        (princ (strcat "\n[9] ReadOnly = " (if ro "TRUE(只读)" "FALSE(可写)")))
      )
    )
  )
  ;; 字体解析
  (setq font (vl-catch-all-apply 'OCS:ResolveSongFont nil))
  (if (vl-catch-all-error-p font)
    (princ (strcat "\n[10] ResolveSongFont = ERROR: " (vl-catch-all-error-message font)))
    (princ (strcat "\n[10] ResolveSongFont = " (vl-prin1-to-string font)))
  )
  ;; Blocks 接口
  (if (vl-catch-all-error-p doc)
    (princ "\n[11] GetBlocks = 跳过（无文档）")
    (progn
      (setq okv (vl-catch-all-apply 'vlax-method-applicable-p (list doc "GetBlocks")))
      (if (vl-catch-all-error-p okv)
        (princ "\n[11a] vlax-method-applicable-p(字符串) = ERROR")
        (princ (strcat "\n[11a] applicable-p \"GetBlocks\" = " (if okv "T" "NIL")))
      )
      (setq okv (vl-catch-all-apply 'vlax-method-applicable-p (list doc 'GetBlocks)))
      (if (vl-catch-all-error-p okv)
        (princ "\n[11b] vlax-method-applicable-p(符号) = ERROR")
        (princ (strcat "\n[11b] applicable-p 'GetBlocks = " (if okv "T" "NIL")))
      )
      (setq okv (vl-catch-all-apply 'vla-get-Blocks (list doc)))
      (if (vl-catch-all-error-p okv)
        (princ (strcat "\n[11c] vla-get-Blocks = ERROR: " (vl-catch-all-error-message okv)))
        (progn
          (princ "\n[11c] vla-get-Blocks = OK")
          (setq okv (vl-catch-all-apply 'vla-get-Count (list okv)))
          (if (vl-catch-all-error-p okv)
            (princ "\n[11d] vla-get-Count = ERROR")
            (princ (strcat "\n[11d] Blocks Count = " (itoa okv)))
          )
        )
      )
    )
  )
  (princ "\n==== 诊断结束；把以上输出发给开发 ====")
  (princ)
)

;; 日期：2026-10-13。最后一行显示执行结果，保留部分完成与回滚的真实状态。
(defun OCS:elapsedSeconds (start finish / delta)
  (if (and (numberp start) (numberp finish))
    (progn
      ;; 使用实数减法避免 32 位整数溢出，支持 MILLISECS 一次回绕。
      (setq delta (- (+ 0.0 finish) start))
      (if (< delta 0.0) (setq delta (+ delta 4294967296.0)))
      (/ delta 1000.0))
    nil)
)

(defun OCS:timerStart ()
  (setq *OCS:ClockStart* (OCS:logVar "MILLISECS")
        *OCS:PhaseStart* *OCS:ClockStart* *OCS:PhaseName* "初始化"
        *OCS:PhaseTimes* nil)
)

(defun OCS:timerPhase (name / now seconds)
  (setq now (OCS:logVar "MILLISECS")
        seconds (OCS:elapsedSeconds *OCS:PhaseStart* now))
  (if *OCS:PhaseName*
    (progn
      (setq *OCS:PhaseTimes* (cons (list *OCS:PhaseName* seconds) *OCS:PhaseTimes*))
      (OCS:trace "PHASE_TIME" (list "phase" *OCS:PhaseName* "seconds" seconds))
      (if (and *OCS:ConversionMode* (numberp seconds))
        (princ (strcat "\n阶段完成 " *OCS:PhaseName* "，耗时 " (rtos seconds 2 2) " 秒。")))))
  (setq *OCS:PhaseStart* now *OCS:PhaseName* name)
  (if (and *OCS:ConversionMode* name) (princ (strcat "\n正在执行 " name "...")))
)

(defun OCS:timerFinish (report / seconds)
  (OCS:timerPhase nil)
  (setq seconds (OCS:elapsedSeconds *OCS:ClockStart* (OCS:logVar "MILLISECS")))
  (setq report (OCS:putPair report "elapsedSeconds" seconds))
  (setq report (OCS:putPair report "phaseTimes" (reverse *OCS:PhaseTimes*)))
  (OCS:trace "RUN_TIMING" (list "elapsedSeconds" seconds "phaseTimes" (reverse *OCS:PhaseTimes*)))
  (princ (if (numberp seconds)
    (strcat "\n总耗时：" (rtos seconds 2 2) " 秒。")
    "\n总耗时：当前 CAD 未提供可用计时值。"))
  (princ "\nby张裕锋-20261013")
  report
)

(defun OCS:finishMessage (report / status uncovered)
  (setq status (OCS:assocd "status" report "结果未知")
        uncovered (OCS:assocd "uncovered" report 0))
  (cond
    ((and (= status "部分完成") (OCS:assocd "isolationVerified" report nil))
     (strcat "\n==== YJST 部分完成：已保留通过校验的修改，"
       (itoa (OCS:assocd "isolatedObjects" report 0)) " 个异常或关联项目已恢复；详情见日志。 ===="))
    ((or (> (OCS:assocd "errors" report 0) 0)
         (> (OCS:assocd "recoverFailed" report 0) 0)
         (not (member status (list "已完成" "无需修改" "部分完成"))))
     (strcat "\n==== YJST 执行失败：" status "，请查看上方错误明细和日志。 ===="))
    ((or (> (OCS:assocd "tableProtectedMismatch" report 0) 0)
         (> (OCS:assocd "tableDisplayMismatch" report 0) 0))
     (strcat "\n==== YJST 部分完成：仍有 " (itoa uncovered)
             " 处字体未统一，详情见日志。 ===="))
    ((or (= status "部分完成") (> uncovered 0))
     (strcat "\n==== YJST 执行成功（部分完成）：仍有 " (itoa uncovered)
             " 个对象未覆盖，详情见日志；可输入 YJSTCHECK 核查。 ===="))
    ((= status "无需修改") "\n==== YJST 执行成功：无需修改。 ====")
    (T "\n==== YJST 执行成功。 ====")))

(defun c:YJSTFIX ()
  ;; 日期：2026-10-14。独立命令避开工具集同名 .NET YJST 入口；被旧版覆盖时拒绝执行。
  (if (and (equal *OCS:Version* "0.2.28")
           (equal *OCS:DiagnosticsVersion* "2026-11-05-object-isolation-v7"))
    (c:YJST)
    (princ "\n当前宋体脚本已被旧版覆盖。请重新 APPLOAD v0.2.28 修复文件，然后输入 YJSTFIX。"))
  (princ)
)

(defun c:YJSTDIAG ( / *OCS:UndoDiagEnabled*)
  (if (and (equal *OCS:Version* "0.2.28")
           (equal *OCS:DiagnosticsVersion* "2026-11-05-object-isolation-v7"))
    (progn (setq *OCS:UndoDiagEnabled* T) (c:YJSTFIX))
    (princ "\n诊断代码已被其他版本覆盖，请重新 APPLOAD v0.2.28 诊断文件。"))
  (princ)
)

;;; 日期：2026-10-17。用户按 Ctrl+Z 后只读核对转换前快照，不再发送撤销命令。
(defun c:YJSTUNDOCHK ( / r st ent *OCS:Stage* *OCS:TraceActive*)
  (cond
    ((or *OCS:Running* *OCS:UndoMark*)
      (princ "\n仍有未结束操作或异常撤销分组，请先查看 YJSTLOG。"))
    ((not (and *OCS:Plan* *OCS:Wrote*
       (member (OCS:assocd "status" *OCS:LastReport* "") '("已完成" "部分完成"))))
      (princ "\n没有可核对的成功转换记录。请先执行本修复版，再按一次 Ctrl+Z 后核查。"))
    (T
      (setq *OCS:Stage* "撤销后只读核查" *OCS:TraceActive* T)
      (setq r (vl-catch-all-apply 'OCS:rollbackReadbackOk nil))
      (foreach st (OCS:assocd "styles" *OCS:Plan* nil)
        (setq ent (tblobjname "STYLE" (OCS:assocd "name" st "")))
        (OCS:trace "UNDO_STYLE_READBACK" (list "name" (OCS:assocd "name" st "")
          "fontFileBefore" (OCS:assocd "fontFileBefore" st "")
          "bigFontBefore" (OCS:assocd "bigFontBefore" st "")
          "fontBefore" (OCS:assocd "fontBefore" st nil)
          "current" (if ent (OCS:fontState (vlax-ename->vla-object ent) "undo-check") nil))))
      (OCS:trace "UNDO_READBACK" (list "restored" (and (not (vl-catch-all-error-p r)) r)
        "undoctl" (OCS:logVar "UNDOCTL")
        "error" (if (vl-catch-all-error-p r) (vl-catch-all-error-message r) nil)))
      (if (and (not (vl-catch-all-error-p r)) r)
        (princ "\n核对通过：本次记录的字体、文字及字段数据已恢复到转换前。若画面未刷新，请执行 REGENALL。")
        (princ "\n核对未通过：本次记录的数据尚未完整恢复，请提供 YJSTLOG 日志以定位。"))
      (c:YJSTLOG)))
  (princ)
)

(defun OCS:runConversion ( / r report)
  (cond
    (*OCS:Running* (princ "\nYJST 执行失败：上一次运行尚未结束，本次未启动。"))
    (*OCS:UndoMark* (princ "\nYJST 执行失败：上次撤销分组未能关闭，本次未启动，请先检查恢复失败明细。"))
    (T
      (if *OCS:UndoDiagActive* (OCS:undoDiagSafe 'OCS:undoDiagStop (list "next-conversion")))
      (OCS:timerStart)
      (setq *OCS:Running* T *OCS:Plan* nil *OCS:TempState* nil *OCS:Wrote* nil
            *OCS:UndoAttempted* nil *OCS:FailureMessage* nil *OCS:ProbeStyle* nil *OCS:ProbeRegenPending* nil)
      (princ (strcat "\nYJST v" *OCS:Version* " 开始执行。"))
      (OCS:logStart)
      (setq r (vl-catch-all-apply 'OCS:mainFlow nil))
      (if (vl-catch-all-error-p r)
        (progn
          (setq report (OCS:appendError (OCS:runStats (OCS:makeReport "预检失败") nil nil)
                                       *OCS:Stage* (OCS:errorText r)))
          (if *OCS:UndoMark* (setq report (OCS:recoverReport report))))
        (setq report r))
      (OCS:timerPhase "结果输出")
      (setq report (OCS:putPair report "logPath" *OCS:LogPath*))
      (setq *OCS:LastReport* report)
      (OCS:trace "RUN_RESULT" report)
      (setq r (vl-catch-all-apply 'OCS:Report (list report)))
      (if (vl-catch-all-error-p r)
        (OCS:trace "REPORT_ERROR" (vl-catch-all-error-message r)))
      (c:YJSTLOG)
      (princ (OCS:finishMessage report))
      (setq report (OCS:timerFinish report) *OCS:LastReport* report *OCS:Report* report)
      (OCS:refreshWatch report)
      (OCS:trace "RUN_END" (OCS:assocd "status" report "?"))
      (if *OCS:UndoDiagActive*
        (progn (OCS:undoDiagSafe 'OCS:undoDiagConverted (list report)) (OCS:logFlush)))
      (setq *OCS:TraceActive* nil *OCS:Running* nil)))
  (princ)
)

(defun OCS:mainFlow ( / pre plan)
  (OCS:timerPhase "环境与字体预检")
  (OCS:setStage "环境与字体预检")
  (princ "\n[1/3] 检查环境与宋体字体...")
  (setq pre (OCS:Preflight))
  (if (not (OCS:assocd "ok" pre nil))
    (OCS:appendErrors (OCS:makeReport "预检失败") (OCS:problemsOf pre))
    (progn
      (OCS:timerPhase "扫描与生成计划")
      (OCS:setStage "扫描与生成计划")
      (princ "\n[2/3] 读取原始内容并生成修改计划...")
      (setq plan (OCS:BuildPlan))
      (setq *OCS:Plan* (OCS:putPair plan "font" (OCS:assocd "font" pre nil)))
      (OCS:trace "PLAN_READY" (list "styles" (length (OCS:assocd "styles" plan nil))
        "hosts" (length (OCS:assocd "hosts" plan nil)) "targets" (length (OCS:assocd "targets" plan nil))
        "uncovered" (OCS:assocd "unknown" (OCS:assocd "stats" plan nil) 0)))
      (if *OCS:UndoDiagEnabled* (OCS:undoDiagSafe 'OCS:undoDiagBegin nil))
      (if (and (OCS:hasPlannedWrites) (not (OCS:beginUndoGroup)))
        (OCS:appendError (OCS:makeReport "预检失败") "UNDO" "无法建立撤销分组，未写入业务数据")
        (progn
          (OCS:timerPhase "更新字体与校验")
          (OCS:setStage "写入与校验")
          (princ "\n[3/3] 更新字体并读回校验...")
          (OCS:executeWrites)))))
)

(defun OCS:beginUndoGroup ( / before after r ok)
  ;; 扫描可能触发第三方反应器，开始写入前再次检查，绝不接管外部分组。
  (setq before (OCS:logVar "UNDOCTL"))
  (if (or (not (OCS:activeDoc)) *OCS:UndoMark*
          (not (OCS:undoAllP before)) (/= 0 (logand before 8)))
    nil
    (progn
      (setq r (vl-catch-all-apply 'command-s (list "_.UNDO" "_BEgin"))
            after (OCS:logVar "UNDOCTL"))
      (if (OCS:undoGroupActiveP after) (setq *OCS:UndoMark* T *OCS:Wrote* nil))
      (setq ok (and (not (vl-catch-all-error-p r)) *OCS:UndoMark*))
      (OCS:trace "UNDO_BEGIN" (list "before" before "after" after "ok" ok
        "error" (if (vl-catch-all-error-p r) (vl-catch-all-error-message r) nil)))
      ;; 命令报错但已建立空分组时，只关闭该分组，绝不执行 U。
      (if (and (not ok) *OCS:UndoMark*) (OCS:endUndoGroup))
      ok))
)

;;; 日期：2026-11-05。失败先原生撤销并核验，再排除异常单元重放；不手写恢复私有 CAD 数据。
(defun OCS:unitBlockedP (kind id units / found unit)
  (foreach unit units
    (if (and (= kind (car unit)) (= (strcase id) (cadr unit))) (setq found T)))
  found
)

(defun OCS:unitFailure (kind id message)
  (if (or *OCS:EscRequested*
          (OCS:strContains (strcase message) "CANCEL")
          (OCS:strContains (strcase message) "CONSOLE BREAK")
          (OCS:strContains (strcase message) "USER BREAK")
          (OCS:strContains (strcase message) "QUIT / EXIT ABORT")
          (OCS:strContains message "取消") (OCS:strContains message "中断"))
    (setq *OCS:IsolationFatal* T)
    (if (not (OCS:unitBlockedP kind id *OCS:UnitFailures*))
      (progn
        (setq *OCS:UnitFailures* (cons (list kind (strcase id) message) *OCS:UnitFailures*))
        (OCS:trace "OBJECT_FAILURE" (list "kind" kind "id" id "error" message)))))
)

(defun OCS:unitCall (kind id fn args / r message)
  (setq *OCS:FailureMessage* nil r (vl-catch-all-apply fn args))
  (if (vl-catch-all-error-p r)
    (progn
      (setq message (OCS:errorText r))
      (OCS:unitFailure kind id message)
      (list "ok" nil "error" message))
    r)
)

(defun OCS:tableUsesBlockedStyle (table units / rows cols info row col count n name found)
  (setq rows (OCS:requireProp table 'Rows) cols (OCS:requireProp table 'Columns)
        info (OCS:tableContentInfo table rows cols) row 0)
  (while (< row rows)
    (setq col 0)
    (while (< col cols)
      (setq count (nth (+ (* row cols) col) (OCS:assocd "counts" info nil)) n 0)
      (if (not (numberp count)) (OCS:fail "无法确认表格样式依赖，停止隔离重试"))
      (while (< n count)
        (setq name (OCS:mustCall 'vla-GetTextStyle2 (list table row col n)))
        (if (not (OCS:stringp name)) (OCS:fail "无法读取表格样式依赖，停止隔离重试"))
        (if (OCS:unitBlockedP "STYLE" name units) (setq found T))
        (setq n (1+ n)))
      (setq col (1+ col)))
    (setq row (1+ row)))
  found
)

(defun OCS:targetUsesBlockedStyle (target units / hasStyles unit kind name)
  (foreach unit units (if (= (car unit) "STYLE") (setq hasStyles T)))
  (if hasStyles
    (progn
      (setq kind (OCS:assocd "kind" target ""))
      (cond
        ((= kind "table") (OCS:tableUsesBlockedStyle (OCS:assocd "obj" target nil) units))
        ((member kind '("text" "mtext" "attrib" "attdef"))
         (setq name (OCS:requireProp (OCS:assocd "obj" target nil) 'StyleName))
         (OCS:unitBlockedP "STYLE" name units))
        ;; 引线、标注等多层样式的依赖尚未完整建模，样式失败时一并保留原局部内容。
        (T T))))
)

(defun OCS:prepareIsolationPlan (base blocked / plan baseline protected item id excluded
                                      keptStyles oldStyles keptTargets oldTargets keptFields oldFields hasStyles unit)
  (setq plan base baseline (list "styles" nil "targets" nil "fieldEdits" nil))
  (foreach unit blocked
    (if (= (car unit) "STYLE") (setq hasStyles T)
      (setq excluded (cons (cadr unit) excluded))))
  (foreach item (OCS:assocd "styles" base nil)
    (if (OCS:unitBlockedP "STYLE" (OCS:assocd "name" item "") blocked)
      (setq oldStyles (cons item oldStyles)) (setq keptStyles (cons item keptStyles))))
  (foreach item (OCS:assocd "targets" base nil)
    (setq id (OCS:assocd "handle" (OCS:assocd "host" item nil) "?"))
    (if (OCS:targetUsesBlockedStyle item blocked) (setq excluded (cons (strcase id) excluded))))
  (foreach item (OCS:assocd "fieldEdits" base nil)
    (if (and hasStyles (OCS:tableUsesBlockedStyle (OCS:assocd "table" item nil) blocked))
      (setq excluded (cons (strcase (OCS:assocd "tableHandle" item "?")) excluded))))
  (foreach item (OCS:assocd "targets" base nil)
    (setq id (strcase (OCS:assocd "handle" (OCS:assocd "host" item nil) "?")))
    (if (member id excluded) (setq oldTargets (cons item oldTargets))
      (setq keptTargets (cons item keptTargets))))
  (foreach item (OCS:assocd "fieldEdits" base nil)
    (if (member (strcase (OCS:assocd "tableHandle" item "?")) excluded)
      (setq oldFields (cons item oldFields)) (setq keptFields (cons item keptFields))))
  (foreach item (OCS:assocd "protectedCells" base nil)
    (if (not (member (strcase (OCS:assocd "handle" item "?")) excluded))
      (setq protected (cons item protected))))
  (setq plan (OCS:putPair plan "styles" (reverse keptStyles))
        plan (OCS:putPair plan "targets" (reverse keptTargets))
        plan (OCS:putPair plan "fieldEdits" (reverse keptFields))
        plan (OCS:putPair plan "protectedCells" (reverse protected))
        baseline (OCS:putPair baseline "styles" (reverse oldStyles))
        baseline (OCS:putPair baseline "targets" (reverse oldTargets))
        baseline (OCS:putPair baseline "fieldEdits" (reverse oldFields)))
  (list "plan" plan "baseline" baseline)
)

(defun OCS:isolationBaselineOk ( / ok r edit current child *OCS:Plan*)
  (setq ok T)
  (if *OCS:IsolationBaseline*
    (progn
      ;; 原生 Undo 已恢复整份对象；重放后只读确认排除项仍保持原始内容与数值。
      (setq *OCS:Plan* (OCS:putPair *OCS:IsolationBaseline* "fieldEdits" nil)
            r (vl-catch-all-apply 'OCS:rollbackReadbackOk nil))
      (if (or (vl-catch-all-error-p r) (not r)) (setq ok nil))
      (foreach edit (OCS:assocd "fieldEdits" *OCS:IsolationBaseline* nil)
        (setq current (entget (OCS:assocd "ent" edit nil)) child (entget (OCS:assocd "childEnt" edit nil)))
        (if (not (and
          (equal (OCS:fieldDefinition current) (OCS:fieldDefinition (OCS:assocd "before" edit nil)))
          (equal (OCS:fieldDefinition child) (OCS:fieldDefinition (OCS:assocd "childBefore" edit nil)))
          (equal (OCS:fieldValueSignature child) (OCS:fieldValueSignature (OCS:assocd "childBefore" edit nil)) 1e-9)
          (OCS:fieldTableLinkOk edit)
          (equal (OCS:assocd "layout" edit nil)
            (OCS:tableLayout (OCS:assocd "table" edit nil)
              (OCS:requireProp (OCS:assocd "table" edit nil) 'Rows)
              (OCS:requireProp (OCS:assocd "table" edit nil) 'Columns)) 1e-9))) (setq ok nil)))
      (OCS:trace "ISOLATION_BASELINE" (list "ok" ok))))
  ok
)

(defun OCS:isolationUnitCount (baseline / keys item key)
  (foreach item (OCS:assocd "styles" baseline nil)
    (setq keys (cons (list "STYLE" (strcase (OCS:assocd "name" item ""))) keys)))
  (foreach item (OCS:assocd "targets" baseline nil)
    (setq key (list "HOST" (strcase (OCS:assocd "handle" (OCS:assocd "host" item nil) "?"))))
    (if (not (member key keys)) (setq keys (cons key keys))))
  (foreach item (OCS:assocd "fieldEdits" baseline nil)
    (setq key (list "HOST" (strcase (OCS:assocd "tableHandle" item "?"))))
    (if (not (member key keys)) (setq keys (cons key keys))))
  (length keys)
)

(defun OCS:executeWrites ( / base blocked report r done unit previous prepared attempts details
                            *OCS:UnitFailures* *OCS:IsolationFatal* *OCS:IsolationBaseline*)
  (setq base *OCS:Plan* attempts 0)
  (while (not done)
    (setq attempts (1+ attempts) *OCS:UnitFailures* nil *OCS:IsolationFatal* nil *OCS:FailureMessage* nil)
    (setq r (vl-catch-all-apply 'OCS:executeAttempt nil))
    (if (vl-catch-all-error-p r)
      (progn
        (setq *OCS:IsolationFatal* T
              report (OCS:appendError (OCS:runStats (OCS:makeReport "预检失败") nil nil) *OCS:Stage* (OCS:errorText r)))
        (if *OCS:UndoMark* (setq report (OCS:recoverReport report))))
      (setq report r))
    (setq done T)
    (if (and (= (OCS:assocd "status" report "") "失败已回滚")
             (not *OCS:IsolationFatal*) *OCS:UnitFailures*)
      (progn
        (setq previous (length blocked))
        (foreach unit (reverse *OCS:UnitFailures*)
          (if (not (OCS:unitBlockedP (car unit) (cadr unit) blocked)) (setq blocked (cons unit blocked))))
        ;; 每次必须排除至少一个新单元；同一失败再次出现说明无法隔离，禁止无界重试。
        (if (> (length blocked) previous)
          (progn
            (setq *OCS:FailureMessage* nil)
            (setq prepared (vl-catch-all-apply 'OCS:prepareIsolationPlan (list base blocked)))
            (if (vl-catch-all-error-p prepared)
              (setq report (OCS:appendError report "ISOLATION" (OCS:errorText prepared)))
              (progn
                (setq *OCS:Plan* (OCS:assocd "plan" prepared nil)
                      *OCS:IsolationBaseline* (OCS:assocd "baseline" prepared nil))
                (setq r (vl-catch-all-apply 'OCS:hasPlannedWrites nil))
                (if (vl-catch-all-error-p r)
                  (setq report (OCS:appendError report "ISOLATION" (OCS:errorText r))))
                (if (and (not (vl-catch-all-error-p r)) r)
                  (progn
                    (setq *OCS:UndoAttempted* nil)
                    (if (OCS:beginUndoGroup)
                      (progn
                        (OCS:trace "ISOLATION_RETRY" (list "attempt" (1+ attempts) "excluded" (reverse blocked)))
                        (princ (strcat "\n异常单元已恢复，排除 " (itoa (length blocked)) " 项后继续处理其余项目..."))
                        (setq done nil))
                      (progn
                        (setq report (OCS:appendError report "UNDO" "无法为保留项目建立新的撤销分组，未重放"))
                        (if *OCS:UndoMark* (setq report (OCS:recoverReport report)))))))))))))
  )
  (if (and blocked (member (OCS:assocd "status" report "") '("已完成" "部分完成" "无需修改")))
    (progn
      (foreach unit (reverse blocked) (setq details (cons (list (strcat (car unit) ":" (cadr unit)) (caddr unit)) details)))
      (setq report (OCS:putPair report "status" "部分完成")
            report (OCS:putPair report "errors" (length blocked))
            report (OCS:putPair report "errorDetail" (reverse details))
            report (OCS:putPair report "isolationVerified" T)
            report (OCS:putPair report "isolatedObjects" (OCS:isolationUnitCount *OCS:IsolationBaseline*))
            report (OCS:putPair report "isolatedDetails" (reverse blocked))
            report (OCS:putPair report "isolationAttempts" attempts)
            report (OCS:putPair report "stylesScanned" (length (OCS:assocd "styles" base nil))))
      (OCS:trace "ISOLATION_RESULT" report)))
  (if (member (OCS:assocd "status" report "") '("失败已回滚" "预检失败"))
    (progn
      ;; 整批恢复后的修改计数必须为零，不能把尝试过的写入当成最终保留。
      (foreach unit '("stylesModified" "fontRunsChanged" "fieldFontsChanged" "tableContents")
        (setq report (OCS:putPair report unit 0)))))
  (if (= (OCS:assocd "status" report "") "恢复失败")
    (setq report (OCS:putPair report "retainedUnknown" T)))
  report
)

;; 执行一轮写入与检查；对象隔离调度由 OCS:executeWrites 负责。
(defun OCS:executeAttempt ( / report stylesRes hostsRes verifyRes probe fieldRes)
  (setq report (OCS:makeReport "进行中"))
  (if (OCS:hasPlannedWrites)
    (progn
      (if *OCS:ConversionMode* (OCS:timerPhase "字体试写与检查"))
      (OCS:setStage "分组内字体试写")
      (setq probe (OCS:verifyFontWrite (OCS:assocd "font" *OCS:Plan* nil)))
      (if (OCS:hasError probe) (OCS:fail (OCS:fmt (OCS:problemsOf probe))))
      (setq *OCS:Plan* (OCS:putPair *OCS:Plan* "font" probe))))
  (OCS:lockLayersNeeded)
  (OCS:unlockTempLayers)
  (if *OCS:ConversionMode* (OCS:timerPhase "写入共享文字样式"))
  (OCS:setStage "写入样式")
  (setq stylesRes (OCS:applyAllStyles))
  (if (OCS:assocd "error" stylesRes nil)
    (setq report (OCS:appendError report "STYLE" (OCS:assocd "error" stylesRes "")))
    (progn
      (if *OCS:ConversionMode* (OCS:timerPhase "写入局部字体覆盖"))
      (OCS:setStage "写入字段包装字体")
      (setq fieldRes (OCS:applyFieldFontEdits))
      (if (OCS:assocd "error" fieldRes nil)
        (setq report (OCS:appendError report "FIELD" (OCS:assocd "error" fieldRes "")))
        (setq hostsRes (OCS:applyAllHosts)))))
  (if (OCS:assocd "error" hostsRes nil)
    (setq report (OCS:appendError report "HOST" (OCS:assocd "error" hostsRes ""))))
  (setq report (OCS:runStats report stylesRes hostsRes))
  (setq report (OCS:putPair report "fieldFontsChanged" (OCS:assocd "changed" fieldRes 0)))
  (setq report (OCS:putPair report "fontRunsChanged"
    (+ (OCS:assocd "fontRunsChanged" report 0) (OCS:assocd "changed" fieldRes 0))))
  (if *OCS:ConversionMode* (OCS:timerPhase "恢复临时状态"))
  (OCS:setStage "恢复临时状态")
  (if (not (OCS:restoreTempState))
    (progn (setq *OCS:IsolationFatal* T)
      (setq report (OCS:appendError report "RESTORE" "临时状态恢复失败"))))
  (if (= (OCS:assocd "errors" report 0) 0)
    (progn
      (OCS:timerPhase "再生与读回校验")
      (OCS:setStage "再生与校验")
      (OCS:TestFault "regen-check")
      (setq verifyRes (OCS:VerifyDrawing))
      (if (not (OCS:assocd "ok" verifyRes nil))
        (setq report (OCS:appendError report "VERIFY" (OCS:assocd "error" verifyRes "读回失败")))
        (if (not (OCS:readbackFieldFontEdits))
          (setq report (OCS:appendError report "FIELD" "再生后字段代码或非字体数据变化"))
           (if (not (OCS:isolationBaselineOk))
             (progn (setq *OCS:IsolationFatal* T)
               (setq report (OCS:appendError report "ISOLATION" "排除项目的原始数据受到影响，停止保留修改")))
             (setq report (OCS:verifyProtectedCells report)))))))
  (if (> (OCS:assocd "errors" report 0) 0)
    (OCS:recoverReport report)
    (if (not (OCS:endUndoGroup))
      (progn (setq *OCS:IsolationFatal* T)
        (OCS:recoverReport (OCS:appendError report "UNDO" "关闭撤销分组失败")))
      (progn
        ;; 日期：2026-10-13。额外天正核查由 YJSTCHECK 按需执行，转换读回与回滚校验仍保留。
        (OCS:putPair report "status"
          (cond ((> (OCS:assocd "uncovered" report 0) 0) "部分完成")
                ((and (= (OCS:assocd "stylesModified" report 0) 0)
                      (= (OCS:assocd "fontRunsChanged" report 0) 0)) "无需修改")
                (T "已完成"))))))
)

;;; 日期：2026-10-13。天正公开字体只读核验；未知结构不推断通过。
(defun OCS:checkFlow ( / stats report)
  ;; 重新枚举当前文档，不能复用上次 YJST 的对象引用或转换前状态。
  (setq stats (OCS:CollectHosts))
  (if (OCS:hasError stats) (OCS:fail (OCS:fmt (OCS:problemsOf stats))))
  (setq *OCS:Plan* (list "stats" stats))
  (setq report (OCS:verifyTchReport (OCS:runStats (OCS:makeReport "核查完成") nil nil)))
  (if (or (> (OCS:assocd "tchMismatch" report 0) 0)
          (> (OCS:assocd "tchUnknown" report 0) 0))
    (OCS:putPair report "status" "核查完成，存在不一致或无法核验项")
    report)
)

;; 日期：2026-11-04。正式命令使用已通过大图现场验证的候选扫描和单次再生。
(defun c:YJST ()
  (OCS:performanceCommand 'fast))

;; 日期：2026-11-04。样式对照仅供内部诊断，不再注册用户命令。
(defun OCS:styleCommand ()
  (OCS:performanceCommand 'styles))

;; 同一 CAD 会话可能加载过测试版，解除其遗留的命令注册。
(vl-catch-all-apply 'vl-acad-undefun (list 'c:YJSTSTYLE))

;; 日期：2026-11-04。独立测试命令避开工具集 YJST 的重新加载入口。
(defun c:YJSTFAST ()
  (c:YJST))

(defun OCS:performanceCommand (mode / *OCS:ConversionMode* result report recovered)
  (if (and (equal *OCS:Version* "0.2.28")
           (equal *OCS:DiagnosticsVersion* "2026-11-05-object-isolation-v7"))
    (progn
      (setq *OCS:ConversionMode* mode)
      (if (equal mode 'styles) (princ "\n内部样式对照：仅处理共享文字样式。"))
      (setq result (vl-catch-all-apply 'OCS:runConversion nil))
      (if (vl-catch-all-error-p result)
        (progn
          (if *OCS:UndoMark*
            (progn
              (setq report (OCS:appendError (OCS:makeReport "进行中") *OCS:Stage* (vl-catch-all-error-message result)))
              (setq recovered (vl-catch-all-apply 'OCS:recoverReport (list report)))
              (if (not (vl-catch-all-error-p recovered)) (setq *OCS:LastReport* recovered))))
          (OCS:trace "COMMAND_INTERRUPTED" (vl-catch-all-error-message result))
          (vl-catch-all-apply 'OCS:logFlush nil)
          (setq *OCS:TraceActive* nil *OCS:Running* nil)
          (princ (strcat "\nYJST 命令已中断，原因 " (vl-catch-all-error-message result) "。输入 YJSTLOG 查看记录。")))))
    (princ "\n宋体脚本已被其他版本覆盖，请重新 APPLOAD v0.2.28 文件。"))
  (princ))

(defun c:YJSTCHECK ( / r report *OCS:CheckOnly* *OCS:Plan* *OCS:FailureMessage*)
  (cond
    (*OCS:Running* (princ "\nYJSTCHECK 未启动：上一次运行尚未结束。"))
    (*OCS:UndoMark* (princ "\nYJSTCHECK 未启动：请先处理上次恢复失败。"))
    (T
      (OCS:timerStart)
      (setq *OCS:Running* T *OCS:CheckOnly* T)
      (princ (strcat "\nYJSTCHECK v" *OCS:Version* " 开始只读核查当前图纸的天正公开字体..."))
      (OCS:logStart)
      (OCS:trace "COMMAND" "YJSTCHECK")
      (OCS:timerPhase "天正公开字体核查")
      (setq r (vl-catch-all-apply 'OCS:checkFlow nil))
      (setq report (if (vl-catch-all-error-p r)
        (OCS:appendError (OCS:makeReport "核查失败") *OCS:Stage* (OCS:errorText r)) r))
      (OCS:timerPhase "结果输出")
      (setq report (OCS:putPair report "logPath" *OCS:LogPath*)
            *OCS:LastCheckReport* report)
      (OCS:trace "RUN_RESULT" report)
      (princ (strcat "\n天正公开字体核查：通过 " (itoa (OCS:assocd "tchPassed" report 0))
        "　不一致 " (itoa (OCS:assocd "tchMismatch" report 0))
        "　无法核验 " (itoa (OCS:assocd "tchUnknown" report 0))
        "　错误 " (itoa (OCS:assocd "errors" report 0))))
      (princ "\n仅核查公开样式与可读内容；未覆盖及核查明细见日志或 *OCS:LastCheckReport*。")
      (c:YJSTLOG)
      (princ (strcat "\n==== YJSTCHECK " (OCS:assocd "status" report "核查失败") " ==== "))
      (setq report (OCS:timerFinish report) *OCS:LastCheckReport* report)
      (OCS:trace "RUN_END" (OCS:assocd "status" report "核查失败"))
      (setq *OCS:TraceActive* nil *OCS:Running* nil)))
  (princ)
)

(defun OCS:tchKind (typ)
  (cond ((= (strcase typ) "TDBTEXT") "TCH_TEXT")
        ((= (strcase typ) "TDBMTEXT") "TCH_MTEXT")
        ((= (strcase typ) "TDBDRAWINGNAME") "TCH_DRAWINGNAME")
        ((= (strcase typ) "TDBSYMBMULTILEADER") "TCH_MULTILEADER")
        ((= (strcase typ) "TDBDIMENSION2") "TCH_DIMENSION2")
        (T nil))
)

;; 只取指定子类内的字段，不把其他子类和 XData 混入内容或样式。
(defun OCS:tchSection (data section / active out p)
  (setq active nil out nil)
  (foreach p data
    (cond ((= (car p) 100) (setq active (= (cdr p) section)))
          ((>= (car p) 1000) (setq active nil))
          (active (setq out (cons p out)))))
  (reverse out)
)

(defun OCS:tchOne (data code / values p)
  (setq values nil)
  (foreach p data (if (= (car p) code) (setq values (cons (cdr p) values))))
  (if (= (length values) 1) (car values) nil)
)

(defun OCS:checkTchObject (item / data kind section refs texts codes code val ent st scan reason status names)
  (setq data (entget (vlax-vla-object->ename (OCS:assocd "obj" item nil)))
        kind (OCS:tchKind (OCS:assocd "type" item ""))
        refs nil texts nil reason nil status "pass" names nil)
  (if (= kind "TCH_DIMENSION2")
    (list "status" "unknown" "reason" "天正标注未适配可完整核验的公开字体结构，未调用 TextOverride")
    (if (or (not data) (not (equal (OCS:assocd 0 data "") kind)))
    (list "status" "unknown" "reason" "entget 未返回匹配的天正公开记录")
    (progn
      (cond
        ((= kind "TCH_DRAWINGNAME")
         (setq section (OCS:tchSection data "TDbDrawingName") codes (list 1 2))
         (foreach code (list 340 341)
           (setq val (OCS:tchOne section code))
           (setq ent (if (OCS:stringp val) (handent val) val))
           (setq refs (cons ent refs))))
        ((= kind "TCH_MULTILEADER")
         (setq val (OCS:tchOne (OCS:tchSection data "TDbSymbWithText") 7))
         (setq refs (list (if (and (OCS:stringp val) (/= val "")) (tblobjname "STYLE" val) nil)))
         (setq section (OCS:tchSection data "TDbSymbMultiLeader") codes (list 1 2)))
        (T
         (setq section (OCS:tchSection data "TDbText") codes (list 1))
         (setq val (OCS:tchOne section 7))
         (setq refs (list (if (and (OCS:stringp val) (/= val "")) (tblobjname "STYLE" val) nil)))
         (if (and (= kind "TCH_MTEXT") (not (OCS:tchSection data "TDbMText")))
           (setq reason "缺少 TDbMText 子类数据" status "unknown"))))
      (foreach code codes
        (setq val (OCS:tchOne section code))
        (if (not (OCS:stringp val))
          (setq reason "文字字段缺失或重复" status "unknown")
          (setq texts (cons val texts))))
      ;; 未知分段内容不只检查第一段；字段表达式也不猜测显示字体。
      (if (assoc 3 section) (setq reason "存在尚未适配的分段文字" status "unknown"))
      (foreach val texts
        (if (OCS:containsField val)
          (setq reason "含字段表达式，无法完整核验" status "unknown")
          (progn
            (setq scan (OCS:NormalizeFontRuns val (OCS:fontTarget)))
            (cond ((OCS:assocd "issues" scan nil)
                   (setq reason "文字格式无法完整解析" status "unknown"))
                  ((and (> (OCS:assocd "changes" scan 0) 0) (/= status "unknown"))
                   (setq reason "可读文字含非宋体局部字体覆盖" status "mismatch"))))))
      (foreach ent refs
        (setq st (if ent (entget ent) nil))
        (if (not (equal (OCS:assocd 0 st "") "STYLE"))
          (setq reason "样式引用缺失或未指向 STYLE" status "unknown")
          (progn
            (setq names (cons (OCS:assocd 2 st "?") names))
            (if (and (not (OCS:styleIsTarget ent)) (/= status "unknown"))
              (setq reason "引用样式不是目标宋体或大字体非空" status "mismatch")))))
      (list "status" status "reason" (if reason reason "公开样式引用与可读内容符合宋体要求")
            "styles" (reverse names)))))
)

(defun OCS:verifyTchReport (report / candidates item r saved passed mismatch unknown details issues handles entry kept count)
  (setq candidates (OCS:assocd "tchCandidates" (OCS:assocd "stats" *OCS:Plan* nil) nil)
        passed 0 mismatch 0 unknown 0 details nil issues nil handles nil)
  (foreach item candidates
    (OCS:setStage (strcat "天正公开字体核验 [" (OCS:assocd "handle" item "?") "]"))
    (setq saved *OCS:FailureMessage*)
    (setq r (vl-catch-all-apply 'OCS:checkTchObject (list item)))
    (setq *OCS:FailureMessage* saved)
    (if (vl-catch-all-error-p r)
      (setq r (list "status" "unknown" "reason" (vl-catch-all-error-message r))))
    (setq r (OCS:putPair r "handle" (OCS:assocd "handle" item "?")))
    (setq r (OCS:putPair r "type" (OCS:assocd "type" item "?")))
    (setq r (OCS:putPair r "location" (OCS:ctxStr (OCS:assocd "ctx" item nil))))
    (OCS:trace "TCH_VERIFY" r)
    (setq details (cons r details))
    (cond ((= (OCS:assocd "status" r "") "pass")
           (setq passed (1+ passed) handles (cons (OCS:assocd "handle" item "?") handles)))
          ((= (OCS:assocd "status" r "") "mismatch") (setq mismatch (1+ mismatch)))
          (T (setq unknown (1+ unknown))))
    (if (/= (OCS:assocd "status" r "") "pass") (setq issues (cons r issues))))
  (setq kept nil count 0)
  (foreach entry (OCS:assocd "uncoveredDetail" report nil)
    (if (and (= (car entry) "PROXY_OR_PRO") (member (cadr entry) handles))
      (setq count (1+ count)) (setq kept (cons entry kept))))
  (setq report (OCS:putPair report "uncovered" (- (OCS:assocd "uncovered" report 0) count)))
  (setq report (OCS:putPair report "uncoveredDetail" (reverse kept)))
  (setq report (OCS:putPair report "tchChecked" T))
  (setq report (OCS:putPair report "tchPassed" passed))
  (setq report (OCS:putPair report "tchMismatch" mismatch))
  (setq report (OCS:putPair report "tchUnknown" unknown))
  (setq report (OCS:putPair report "tchDetails" (reverse details)))
  (OCS:putPair report "tchIssues" (reverse issues))
)

(defun OCS:applyAllStyles ( / modified err r st ent updated)
  (setq modified 0 err nil updated nil)
  (foreach st (OCS:assocd "styles" *OCS:Plan* nil)
    (OCS:setStage (strcat "写入样式 " (OCS:assocd "name" st "?")))
    (setq ent (tblobjname "STYLE" (OCS:assocd "name" st "")))
    (if (and (not err) (not (and ent (OCS:styleIsTarget ent))))
      (progn
        (OCS:TestFault "style-write")
        (setq r (OCS:unitCall "STYLE" (OCS:assocd "name" st "") 'OCS:ApplyStyle (list (OCS:activeDoc) st)))
        (if (OCS:assocd "ok" r nil)
          (progn
            (setq modified (1+ modified))
            (setq st (OCS:putPair st "fontExpected" (OCS:assocd "fontExpected" r nil))))
          (progn (setq err (OCS:assocd "error" r "未知错误"))
            (OCS:unitFailure "STYLE" (OCS:assocd "name" st "") err))
        )
      )
    )
    ;; 未修改的目标样式也记录本轮基线，防止宿主写入/再生改变字体表示或粗斜体。
    (if (and (not err) ent (not (OCS:assocd "fontExpected" st nil)))
      (setq st (OCS:putPair st "fontExpected" (OCS:fontState (vlax-ename->vla-object ent) "style-unchanged"))))
    (setq updated (cons st updated))
  )
  (setq *OCS:Plan* (OCS:putPair *OCS:Plan* "styles" (reverse updated)))
  (list "modified" modified "error" err)
)

(defun OCS:applyAllHosts ( / changes tableContents target host data r err)
  (setq changes 0 tableContents 0 err nil)
  (foreach target (OCS:assocd "targets" *OCS:Plan* nil)
    (if (not err)
      (progn
        (setq host (OCS:assocd "host" target nil))
        (OCS:setStage (strcat "写入宿主 " (OCS:assocd "handle" host "?")))
        (OCS:TestFault "content-write")
        (setq data target)
        (if (/= (OCS:assocd "kind" data "") "table")
          (setq data (OCS:putPair data "text" (OCS:assocd "newText" data ""))))
        (setq r (OCS:unitCall "HOST" (OCS:assocd "handle" host "?") 'OCS:WriteHost (list host data)))
        (if (OCS:assocd "ok" r nil)
          (progn
            (setq changes (+ changes (OCS:assocd "changes" target 0)))
            (setq tableContents (+ tableContents (OCS:assocd "contents" r 0))))
          (progn
            (setq err (strcat (OCS:assocd "handle" host "?") ": " (OCS:assocd "error" r "写入失败")))
            (OCS:unitFailure "HOST" (OCS:assocd "handle" host "?") err))))))
  (list "changes" changes "tableContents" tableContents "error" err)
)

;;; ----------------------------------------------------------------------
;;; 故障注入（仅测试入口，正常运行不受影响）
;;; ----------------------------------------------------------------------
(defun OCS:TestFault (point)
  (if (and *OCS:FaultPoint* (= *OCS:FaultPoint* point))
    (progn
      (setq *OCS:FaultPoint* nil)
      (OCS:fail (strcat "OCS 故障注入：" point))
    )
  )
)

;;; ----------------------------------------------------------------------
;;; 自检入口（纯函数部分，不依赖 CAD 环境）：OCS:SelfTest
;;; ----------------------------------------------------------------------
(defun OCS:SelfTest ( / cases pass fail c in n out r want wantN)
  (setq cases (OCS:selfTestCases) pass 0 fail 0)
  (foreach c cases
    (progn
      (setq in  (car c) want (cadr c) wantN (caddr c))
      (setq r (OCS:NormalizeFontRuns in (list "family" "SimSun" "charSet" 134 "pitchFamily" 22 "appendParams" T)))
      (setq out (OCS:assocd "text" r ""))
      (setq n  (OCS:assocd "changes" r 0))
      (if (and (= out want) (= n wantN))
        (setq pass (1+ pass))
        (progn
          (setq fail (1+ fail))
          (princ (strcat "\nFAIL in=[" in "] got=[" out "] want=[" want "]"))
        )
      )
    )
  )
  (princ (strcat "\nOCS:SelfTest 通过 " (itoa pass) " / 失败 " (itoa fail)))
  ;; 注意：结尾不能写 (setq fail)：目标引擎读入器不接受单参数 setq（实测语法错误），
  ;; 裸符号作为最后表达式返回值，语义相同。
  fail
)

(defun OCS:selfTestCases ( / long1 acc n)
  ;; 与 tests/font-format-cases.json 一一对应：
  ;; C01-plain-inherit, C02-font-arial-bold-italic, C03-height-nested-fonts,
  ;; C04-paragraph-codes, C05-stack-diameter-tolerance, C06-field-code-protected,
  ;; C07-escaped-backslash-brace, C08-long-mixed-text, C09-already-simsun,
  ;; C10-incomplete-code-error, C11-nested-two-fonts, C12-underline-color-preserved,
  ;; C13-second-run-zero, C14-chinese-font-name-in-body, C15-nested-field-inside-format
  (setq long1 "")
  (setq n 0)
  (while (< n 60)
    (setq long1 (strcat long1 "英文 ABC 与中文 宋体测试"))
    (setq n (1+ n))
  )
  (list
    ;; C01
    (list "本页统一使用黑体，字高 3.5。" "本页统一使用黑体，字高 3.5。" 0)
    ;; C02
    (list "{\\fArial|b1|i0;标题正文}" "{\\fSimSun|b1|i0|c134|pf22;标题正文}" 1)
    ;; C03
    (list "{\\H0.7x;\\fSimHei|b0|i1;说明段落}" "{\\H0.7x;\\fSimSun|b0|i1|c134|pf22;说明段落}" 1)
    ;; C04
    (list "\\pl1;第一段\\P第二段\\fTimes New Roman;第三段"
          "\\pl1;第一段\\P第二段\\fSimSun|c134|pf22;第三段" 1)
    ;; C05
    (list "%%c12 \\fISOCPEUR;\\S1/2; 完"
          "%%c12 \\fSimSun|c134|pf22;\\S1/2; 完" 1)
    ;; C06 字段保护（示例字段内容，\f 位于 %<...>% 内）
    (list "值 %<\\f\\H0.5x;\\C1;\\f% \\pr \"0.00\";.Measured|%fml \\f+1; >%结束"
          "值 %<\\f\\H0.5x;\\C1;\\f% \\pr \"0.00\";.Measured|%fml \\f+1; >%结束" 0)
    ;; C07 转义
    (list "路径 C:\\temp\\{图} 与 \\fArial 不变"
          "路径 C:\\temp\\{图} 与 \\fArial 不变" 0)
    ;; C08 长文本（应无修改，完整往返）
    (list long1 long1 0)
    ;; C09 已是宋体
    (list "{\\fSimSun|b0|i0|c134|pf22;已统一}" "{\\fSimSun|b0|i0|c134|pf22;已统一}" 0)
    ;; C10 不完整指令 → 不修改原文（错误由 :issues 报告）
    (list "前面{\\fArial" "前面{\\fArial" 0)
    ;; C11 嵌套两个字体
    (list "{\\fArial|b1|i0;标题}\\P{\\H0.7x;\\fSimHei|b0|i1;说明}"
          "{\\fSimSun|b1|i0|c134|pf22;标题}\\P{\\H0.7x;\\fSimSun|b0|i1|c134|pf22;说明}" 2)
    ;; C12 颜色与字距保持
    (list "\\C3;\\fCourier New;固定\\fSimSun;字宽\\Q5;尾"
          "\\C3;\\fSimSun|c134|pf22;固定\\fSimSun;字宽\\Q5;尾" 1)
    ;; C13 幂等
    (list "{\\fSimSun|b1|i0|c134|pf22;幂等}" "{\\fSimSun|b1|i0|c134|pf22;幂等}" 0)
    ;; C14 正文中的字体名不改
    (list "本页统一使用黑体与 Arial 字体名说明"
          "本页统一使用黑体与 Arial 字体名说明" 0)
    ;; C15 字段嵌套在格式作用域内
    (list "{\\fArial|b1;i;前 %<\\\\AcVar \\f\\\\H;>%后}"
          "{\\fSimSun|b1|c134|pf22;i;前 %<\\\\AcVar \\f\\\\H;>%后}" 1)
  )
)

;;; =====================================================================

;;; 必需数据读取失败时停止，不把异常当作空值。
(defun OCS:mustCall (fn args / r)
  (setq r (OCS:tracedCall fn args))
  (if (vl-catch-all-error-p r)
    (OCS:fail (strcat (vl-symbol-name fn) "：" (vl-catch-all-error-message r))))
  r
)
(defun OCS:requireProp (obj prop)
  (OCS:mustCall (read (strcat "vla-get-" (vl-symbol-name prop))) (list obj))
)
(defun OCS:boolProp (obj prop / value)
  (setq value (OCS:requireProp obj prop))
  (cond ((equal value :vlax-true) T) ((equal value :vlax-false) nil)
        (T (OCS:fail (strcat "无效的布尔属性：" (vl-symbol-name prop)))))
)
(defun OCS:readContent (obj kind prop / text)
  (setq text (OCS:requireProp obj prop))
  (if (not (OCS:stringp text)) (OCS:fail "文字属性未返回字符串"))
  (list "obj" obj "kind" kind "text" text "property" prop
        "protected" (or (OCS:containsField text) (OCS:hasFieldDictionary obj)))
)


(defun OCS:normalValue (value)
  (cond ((equal (type value) 'VARIANT) (OCS:normalValue (OCS:mustCall 'vlax-variant-value (list value))))
        ((equal (type value) 'SAFEARRAY) (OCS:safeArrayToList value))
        (T value))
)


(defun OCS:tableMerge (e row col / merged minrow maxrow mincol maxcol)
  (setq merged (OCS:mustCall 'vla-IsMergedCell (list e row col 'minrow 'maxrow 'mincol 'maxcol)))
  (if (equal merged :vlax-true) (list minrow maxrow mincol maxcol) nil)
)
(defun OCS:tableLayout (e rows cols / row col out)
  (if (or (/= rows (OCS:requireProp e 'Rows)) (/= cols (OCS:requireProp e 'Columns)))
    (OCS:fail "表格行列数变化"))
  (setq row 0 col 0 out (list rows cols))
  (while (< row rows)
    (setq out (append out (list (vla-GetRowHeight e row))) col 0)
    (while (< col cols)
      (setq out (append out (list (OCS:tableMerge e row col))))
      (setq col (1+ col)))
    (setq row (1+ row)))
  (setq col 0)
  (while (< col cols)
    (setq out (append out (list (vla-GetColumnWidth e col))))
    (setq col (1+ col)))
  out
)
(defun OCS:tableMeta (e row col content)
  (list (vla-GetTextStyle2 e row col content) (vla-GetTextHeight2 e row col content)
        (vla-GetCellAlignment e row col) (OCS:colorSnapshot (vla-GetCellContentColor e row col)))
)

;; 日期：2026-11-05。GetContentType=1 同时包含数值与字符串，不能据此回写显示文字。
(defun OCS:tableValueState (e row col content / dataType unitType value)
  (OCS:mustCall 'vla-GetDataType2 (list e row col content 'dataType 'unitType))
  (setq value (OCS:normalValue (OCS:mustCall 'vla-GetValue (list e row col content))))
  (list dataType unitType value)
)

(defun OCS:planTableTextEdit (e row col content raw normalized / state format scan mode reason)
  (setq state (OCS:tableValueState e row col content)
        format (OCS:mustCall 'vla-GetDataFormat (list e row col content)))
  (if (not (OCS:stringp format)) (OCS:fail "表格单元格数据格式未返回字符串"))
  (setq scan (OCS:NormalizeFontRuns format (OCS:fontTarget)))
  (cond
    ((not (or (and (member (car state) '(1 2)) (numberp (caddr state)))
              (and (equal (car state) 4) (OCS:stringp (caddr state)))))
     (setq reason "数据类型尚未适配安全字体写入"))
    ((OCS:assocd "issues" scan nil) (setq reason "数据格式无法完整解析"))
    ((> (OCS:assocd "changes" scan 0) 0) (setq mode "format"))
    ((numberp (caddr state)) (setq reason "数值显示字体不在已知数据格式中，保留原值"))
    (T (setq mode "text")))
  (if reason
    (list "reason" reason)
    (list "edit" (list "row" row "col" col "content" content "before" raw
      "after" (OCS:assocd "text" normalized raw) "meta" (OCS:tableMeta e row col content)
      "writeMode" mode "valueBefore" state "formatBefore" format
      "formatAfter" (if (= mode "format") (OCS:assocd "text" scan format) format))))
)

(defun OCS:tableEditMatches (e edit after / row col content before current valueOk format text ok expected)
  (setq row (OCS:assocd "row" edit 0) col (OCS:assocd "col" edit 0)
        content (OCS:assocd "content" edit 0) before (OCS:assocd "valueBefore" edit nil)
        current (OCS:tableValueState e row col content)
        format (OCS:mustCall 'vla-GetDataFormat (list e row col content))
        text (OCS:mustCall 'vla-GetTextString (list e row col content))
        expected before)
  (if (and after (= (OCS:assocd "writeMode" edit "text") "text"))
    (setq expected (list (car before) (cadr before)
      (OCS:assocd "text" (OCS:NormalizeFontRuns (caddr before) (OCS:fontTarget)) (caddr before)))))
  (setq valueOk (equal expected current 1e-9)
        ok (and valueOk
          (equal format (OCS:assocd (if after "formatAfter" "formatBefore") edit nil))
          (equal text (OCS:assocd (if after "after" "before") edit nil))
          (equal (OCS:assocd "meta" edit nil) (OCS:tableMeta e row col content) 1e-9)))
  (if (not ok)
    (OCS:trace "TABLE_VALUE_MISMATCH" (list "handle" (OCS:requireProp e 'Handle)
      "row" row "col" col "content" content "after" after
      "before" before "current" current "valueOk" valueOk "format" format "text" text)))
  ok
)
(defun OCS:indexErrorP (r / msg)
  (and (vl-catch-all-error-p r)
    (progn
      (setq msg (strcase (vl-catch-all-error-message r)))
      (or (OCS:strContains msg "8002000B") (OCS:strContains msg "INVALID INDEX")
          (OCS:strContains msg "INDEX OUT OF RANGE") (OCS:strContains msg "INVALID INPUT")
          (OCS:strContains msg "无效索引") (OCS:strContains msg "无效的索引")
          (OCS:strContains msg "索引超出范围") (OCS:strContains msg "输入无效"))))
)
;;; 日期：2026-10-14。只在验证过的 AcDbTable 2010 DXF 结构中按 CELL_VALUE 计数。
;;; 未知布局或与 ActiveX 行列数不一致时不猜数量，保留该表的局部字体并报告未覆盖。
(defun OCS:tableDxfCounts (data rows cols / pair active seen inCell nr nc version count counts code value)
  (setq count 0)
  (foreach pair data
    (setq code (car pair) value (cdr pair))
    (if (= code 100)
      (progn
        (setq active (equal value "AcDbTable"))
        (if active (setq seen T))))
    (if active
      (cond
        ((= code 171)
         (if inCell (setq counts (cons count counts)))
         (setq inCell T count 0))
        ((and (not inCell) (= code 280) (null version)) (setq version value))
        ((and (not inCell) (= code 91) (null nr)) (setq nr value))
        ((and (not inCell) (= code 92) (null nc)) (setq nc value))
        ((and inCell (= code 301) (equal value "CELL_VALUE")) (setq count (1+ count))))))
  (if inCell (setq counts (cons count counts)))
  (if (and seen (equal version 0) (equal nr rows) (equal nc cols)
           (= (length counts) (* rows cols)))
    (reverse counts)
    nil)
)

(defun OCS:tableDxfCells (data / active cells cell p)
  (foreach p data
    (if (= (car p) 100) (setq active (equal (cdr p) "AcDbTable")))
    (if active
      (progn
        (if (= (car p) 171)
          (progn (if cell (setq cells (cons (reverse cell) cells))) (setq cell nil)))
        (if (or cell (= (car p) 171)) (setq cell (cons p cell))))))
  (if cell (setq cells (cons (reverse cell) cells)))
  (reverse cells)
)

(defun OCS:tableContentInfo (e rows cols / handle ent data counts)
  (setq handle (OCS:requireProp e 'Handle))
  (setq ent (OCS:mustCall 'handent (list handle)))
  (if ent (setq data (OCS:mustCall 'entget (list ent))))
  (if data (setq counts (OCS:tableDxfCounts data rows cols)))
  (OCS:trace "TABLE_CONTENT_COUNTS" (list "handle" handle "rows" rows "cols" cols
    "source" "DXF_CELL_VALUE" "status" (if counts "known" "unknown") "cells" (length counts)))
  (list "cols" cols "counts" counts "cells" (if counts (OCS:tableDxfCells data) nil))
)

(defun OCS:tableContentCounts (e rows cols)
  (OCS:assocd "counts" (OCS:tableContentInfo e rows cols) nil)
)

(defun OCS:tableCellContentCount (e row col / info)
  (setq info *OCS:TableContentCounts*)
  (if (not info)
    (setq info (OCS:tableContentInfo e (OCS:requireProp e 'Rows) (OCS:requireProp e 'Columns))))
  (nth (+ (* row (OCS:assocd "cols" info 0)) col) (OCS:assocd "counts" info nil))
)

;;; 日期：2026-10-14。受保护内容只读核验，不求值、不替换字段、不写回内容。
(defun OCS:verifyReadOnlyText (text / scan)
  (setq scan (OCS:NormalizeFontRuns text (OCS:fontTarget)))
  (cond
    ((OCS:assocd "issues" scan nil) (list "status" "unknown" "reason" "公开文字格式无法完整解析"))
    ((> (OCS:assocd "changes" scan 0) 0) (list "status" "mismatch" "reason" "公开文字含非宋体局部字体"))
    (T (list "status" "pass" "reason" "公开文字未见非宋体局部字体")))
)

(defun OCS:replaceLiteral (text needle replacement / pos)
  (while (setq pos (OCS:strFindNth text needle 1))
    (setq text (strcat (substr text 1 (1- pos)) replacement
      (substr text (+ pos (strlen needle))))))
  text
)

(defun OCS:fieldLiteralText (code children / i known one two)
  (setq i 0 known T)
  (while (< i children)
    (setq two (strcat "%<\\\\_FldIdx " (itoa i) ">%") one (strcat "%<\\_FldIdx " (itoa i) ">%"))
    (if (not (or (OCS:strFindNth code two 1) (OCS:strFindNth code one 1))) (setq known nil))
    (setq code (OCS:replaceLiteral code two ""))
    (setq code (OCS:replaceLiteral code one ""))
    (setq i (1+ i)))
  (if known code nil)
)

(defun OCS:fieldCacheData (section / active out p)
  (foreach p section
    (if (= (car p) 7) (setq active (equal (cdr p) "ACFD_FIELD_VALUE")))
    (if (= (car p) 98) (setq active nil))
    (if active (setq out (cons p out))))
  (reverse out)
)

(defun OCS:fieldFontStatus (root / pending seen ref ent data section key engine code children childCount
                                  cache dtype status reason r p literal nodes)
  (setq pending (list root) status "pass" nodes 0)
  (while (and pending (= status "pass") (< nodes 128))
    (setq ref (car pending) pending (cdr pending) nodes (1+ nodes))
    (setq ent (if (OCS:stringp ref) (OCS:mustCall 'handent (list ref)) ref))
    (setq data (if ent (OCS:mustCall 'entget (list ent)) nil))
    (setq key (OCS:assocd 5 data nil) section (OCS:tchSection data "AcDbField"))
    (cond
      ((or (not key) (not section) (not (member (OCS:assocd 0 data "") (list "FIELD" "ACAD_FIELD"))))
       (setq status "unknown" reason "字段引用缺失或未返回完整 AcDbField 记录"))
      ((member key seen) (setq status "unknown" reason "字段子项重复或循环引用"))
      (T
       (setq seen (cons key seen) children nil code (OCS:assocd 2 section nil)
         engine (OCS:assocd 1 section nil) childCount (OCS:assocd 90 section nil))
       (foreach p section
         (cond ((= (car p) 360) (setq children (cons (cdr p) children)))
               ((= (car p) 3) (if (and (OCS:stringp code) (OCS:stringp (cdr p)))
                                 (setq code (strcat code (cdr p))) (setq code nil)))))
       (setq children (reverse children) cache (OCS:fieldCacheData section))
       (cond
         ((or (not (OCS:stringp engine)) (not (OCS:stringp code))
              (not (numberp childCount)) (/= childCount (length children)) (> childCount 128))
          (setq status "unknown" reason "字段代码或子项边界不完整"))
         ((/= (OCS:assocd 95 section 0) 2)
          (setq status "unknown" reason "字段尚未成功求值，现有显示结果不能确认"))
         ((= (strcase engine) "_TEXT")
          (setq literal (OCS:fieldLiteralText code childCount))
          (if (or (= childCount 0) (not (OCS:stringp literal))
                  (OCS:strContains literal "%<") (OCS:strContains literal ">%")
                  (OCS:strContains literal "\\\\"))
            (setq status "unknown" reason "文本字段包含未适配的引用结构")
            (progn
              (setq r (OCS:verifyReadOnlyText literal))
              (setq status (OCS:assocd "status" r "unknown") reason (OCS:assocd "reason" r nil)))))
         ((= (strcase engine) "ACEXPR")
          ;; AcExpr 的 \\f 是数值格式参数，不按 MTEXT 字体指令解析表达式。
          (setq dtype (OCS:assocd 90 cache nil))
          (if (not (or (and (equal dtype 1) (numberp (OCS:assocd 91 cache nil)))
                       (and (equal dtype 2) (numberp (OCS:assocd 140 cache nil)))))
            (setq status "unknown" reason "表达式字段缺少已知的数值显示缓存")))
         (T (setq status "unknown" reason "字段求值器尚未适配只读字体核验")))
       (if (= status "pass")
         (foreach p cache
           (if (and (= status "pass") (member (car p) (list 1 9 300 301 302 303)))
             (if (or (= (car p) 9) (= (car p) 303) (not (OCS:stringp (cdr p)))
                     (OCS:containsField (cdr p)))
               (setq status "unknown" reason "字段显示缓存包含未适配的分段或字段内容")
               (progn
                 (setq r (OCS:verifyReadOnlyText (cdr p)))
                 (setq status (OCS:assocd "status" r "unknown") reason (OCS:assocd "reason" r nil)))))))
       (OCS:trace "FIELD_FONT_VERIFY" (list "handle" key "engine" engine "status" status "reason" reason))
       (if (= status "pass") (setq pending (append children pending))))))
  (if (and pending (= status "pass")) (setq status "unknown" reason "字段子项超过核验边界"))
  (list "status" status "reason" (if (= status "pass") "字段子项与现有公开显示结果未见非宋体字体" reason))
)

;;; 日期：2026-10-14。仅计划单一子字段的 _text 包装层字体，不改表达式和数值缓存。
(defun OCS:countDxfCode (data code / count pair)
  (setq count 0)
  (foreach pair data (if (= (car pair) code) (setq count (1+ count))))
  count
)

(defun OCS:planFieldFontEdits (protected / out seen item table data cells cell roots p root ent raw section code scan handle cols row col fieldId childRef childEnt childBefore)
  (setq out nil seen nil)
  (foreach item protected
    (setq table (OCS:assocd "obj" item nil)
          row (OCS:assocd "row" item 0) col (OCS:assocd "col" item 0)
          data (entget (vlax-vla-object->ename table))
          cols (OCS:requireProp table 'Columns)
          cells (OCS:tableDxfCells data)
          cell (nth (+ (* row cols) col) cells)
          roots nil)
    (foreach p cell (if (= (car p) 344) (setq roots (cons (cdr p) roots))))
    (if (and (= (length roots) 1)
             (= (OCS:mustCall 'vla-GetCellState (list table row col)) 0)
             (= (OCS:mustCall 'vla-GetContentType (list table row col)) 2)
             (setq fieldId (OCS:mustCall 'vla-GetFieldId2 (list table row col 0)))
             (numberp fieldId) (/= fieldId 0))
      (progn
        (setq root (car roots) ent (if (OCS:stringp root) (handent root) root)
              raw (if ent (entget ent) nil) section (OCS:tchSection raw "AcDbField")
              handle (OCS:assocd 5 raw nil) code (OCS:assocd 2 section nil)
              childRef (OCS:assocd 360 section nil)
              childEnt (if (OCS:stringp childRef) (handent childRef) childRef)
              childBefore (if childEnt (entget childEnt) nil))
        (if (and handle (not (member handle seen))
                 (= (OCS:assocd 0 raw "") "FIELD")
                 (= (strcase (OCS:assocd 1 section "")) "_TEXT")
                 (= (OCS:assocd 90 section -1) 1)
                 (= (OCS:countDxfCode section 360) 1)
                 (member (OCS:assocd 0 childBefore nil) (list "FIELD" "ACAD_FIELD"))
                 (OCS:stringp code) (OCS:fieldLiteralText code 1)
                 (OCS:containsField code)
                 (= (OCS:countDxfCode section 2) 1)
                 (= (OCS:countDxfCode raw 2) 1)
                 (not (assoc 3 section)))
          (progn
            (setq seen (cons handle seen) scan (OCS:NormalizeFontRuns code (OCS:fontTarget)))
            (if (and (not (OCS:assocd "issues" scan nil)) (> (OCS:assocd "changes" scan 0) 0))
              (progn
                (OCS:trace "FIELD_FONT_PLAN" (list "handle" handle "table" (OCS:assocd "handle" item nil)
                  "row" (OCS:assocd "row" item 0) "col" (OCS:assocd "col" item 0)))
                (setq out (cons (list "handle" handle "ent" ent "before" raw "beforeCode" code
                  "afterCode" (OCS:assocd "text" scan code) "table" table
                  "tableHandle" (OCS:assocd "handle" item nil) "row" row "col" col
                  "fieldId" fieldId "childEnt" childEnt "childBefore" childBefore
                  "layout" (OCS:tableLayout table
                    (OCS:requireProp table 'Rows) cols)) out)))))))))
  (reverse out)
)

(defun OCS:fieldReplaceCode (data value / out pair)
  (foreach pair data
    (setq out (cons (if (= (car pair) 2) (cons 2 value) pair) out)))
  (reverse out)
)

(defun OCS:fieldDefinition (data / section refs fragments p)
  ;; 日期：2026-10-14。330 可属于 ACAD_REACTORS；表格关联另从单元格 344 核验。
  (setq section (OCS:tchSection data "AcDbField") refs nil fragments nil)
  (foreach p section
    (cond ((= (car p) 360) (setq refs (cons p refs)))
          ((= (car p) 3) (setq fragments (cons p fragments)))))
  (list (assoc 0 data) (assoc 5 data)
        (assoc 1 section) (assoc 2 section) (assoc 90 section)
        (reverse refs) (reverse fragments))
)

(defun OCS:fieldTableLinkOk (edit / table row col cols cells cell roots p ref ent)
  (setq table (OCS:assocd "table" edit nil)
        row (OCS:assocd "row" edit 0) col (OCS:assocd "col" edit 0)
        cols (OCS:requireProp table 'Columns)
        cells (OCS:tableDxfCells (entget (vlax-vla-object->ename table)))
        cell (nth (+ (* row cols) col) cells) roots nil)
  (foreach p cell (if (= (car p) 344) (setq roots (cons (cdr p) roots))))
  (if (/= (length roots) 1) nil
    (progn
      (setq ref (car roots) ent (if (OCS:stringp ref) (handent ref) ref))
      (and ent
           (equal (OCS:assocd 5 (entget ent) nil) (OCS:assocd "handle" edit nil))
           (= (OCS:assocd "fieldId" edit 0)
              (OCS:mustCall 'vla-GetFieldId2 (list table row col 0))))))
)

(defun OCS:fieldValueSignature (data / section cache dtype)
  ;; 子表达式的数值及公开显示仍须与计划时一致。
  (setq section (OCS:tchSection data "AcDbField")
        cache (OCS:fieldCacheData section) dtype (OCS:assocd 90 cache nil))
  (list dtype (if (equal dtype 1) (OCS:assocd 91 cache nil) (OCS:assocd 140 cache nil))
        (OCS:assocd 300 cache nil) (OCS:assocd 301 cache nil)
        (OCS:assocd 302 cache nil))
)

(defun OCS:firstDxfDifference (before current / index)
  (setq index 0)
  (while (and before current (equal (car before) (car current)))
    (setq before (cdr before) current (cdr current) index (1+ index)))
  (if (or before current)
    (list "index" index "beforeCode" (if before (car (car before)) nil)
          "currentCode" (if current (car (car current)) nil)) nil)
)

(defun OCS:applyOneFieldFontEdit (edit / ent before current childCurrent after r definitionOk childOk valueOk linkOk)
    (setq ent (OCS:assocd "ent" edit nil) before (OCS:assocd "before" edit nil)
          current (entget ent) childCurrent (entget (OCS:assocd "childEnt" edit nil)))
    (setq definitionOk (equal (OCS:fieldDefinition before) (OCS:fieldDefinition current))
          childOk (equal (OCS:fieldDefinition (OCS:assocd "childBefore" edit nil))
                         (OCS:fieldDefinition childCurrent))
          valueOk (equal (OCS:fieldValueSignature (OCS:assocd "childBefore" edit nil))
                         (OCS:fieldValueSignature childCurrent) 1e-9)
          linkOk (OCS:fieldTableLinkOk edit))
    (if (not (equal current before))
      (OCS:trace "FIELD_PREWRITE_DRIFT" (list "handle" (OCS:assocd "handle" edit "?")
        "firstDifference" (OCS:firstDxfDifference before current)
        "definitionSame" definitionOk "childSame" childOk
        "valueSame" valueOk "tableLinkSame" linkOk)))
    (if (not (and definitionOk childOk valueOk linkOk))
      (OCS:fail (strcat "FIELD " (OCS:assocd "handle" edit "?")
        " 的公式、关联或显示值在写入前变化，停止修改")))
    (setq after (OCS:fieldReplaceCode current (OCS:assocd "afterCode" edit "")))
    (if (not (assoc -1 after)) (setq after (cons (cons -1 ent) after)))
    (setq r (OCS:writeCall 'entmod (list after)))
    (if (or (vl-catch-all-error-p r) (null r))
      (OCS:fail (strcat "FIELD " (OCS:assocd "handle" edit "?") " 字体代码写入失败")))
    (setq *OCS:Wrote* T current (entget ent))
    (if (not (equal (OCS:fieldDefinition current) (OCS:fieldDefinition after)))
      (OCS:fail (strcat "FIELD " (OCS:assocd "handle" edit "?") " 写入后公式或关联变化")))
    (setq edit (OCS:putPair edit "afterDefinition" (OCS:fieldDefinition after)))
    edit
)

(defun OCS:applyFieldFontEdits ( / edit r count tables table handle updated err)
  (setq count 0 tables nil updated nil)
  (foreach edit (OCS:assocd "fieldEdits" *OCS:Plan* nil)
    (if (not err)
      (progn
        (setq r (OCS:unitCall "HOST" (OCS:assocd "tableHandle" edit "?") 'OCS:applyOneFieldFontEdit (list edit)))
        (if (OCS:assocd "error" r nil) (setq err (OCS:assocd "error" r "字段写入失败"))
          (progn
            (setq edit r count (1+ count))
            (if (not (member (OCS:assocd "tableHandle" edit nil) tables))
              (setq tables (cons (OCS:assocd "tableHandle" edit nil) tables)))))))
    ;; 写入中途失败也保留完整基线，原生撤销后须核对所有字段。
    (setq updated (cons edit updated)))
  (setq *OCS:Plan* (OCS:putPair *OCS:Plan* "fieldEdits" (reverse updated)))
  (foreach handle tables
    (if (not err)
      (progn
        (setq table nil)
        (foreach edit (OCS:assocd "fieldEdits" *OCS:Plan* nil)
          (if (= (OCS:assocd "tableHandle" edit nil) handle) (setq table (OCS:assocd "table" edit nil))))
        ;; 日期：2026-10-14。ActiveX 必须显式传入 bForceUpdate；字段写入后强制更新显示块。
        (setq r (OCS:unitCall "HOST" handle 'OCS:writeCall (list 'vla-RecomputeTableBlock (list table :vlax-true))))
        (if (OCS:assocd "error" r nil) (setq err (strcat "表格 " handle " 重建显示块失败：" (OCS:assocd "error" r "")))))))
  (list "changed" count "error" err)
)

(defun OCS:readbackFieldFontEdits ( / ok edit current childCurrent definitionOk childOk valueOk linkOk layoutOk)
  (setq ok T)
  (foreach edit (OCS:assocd "fieldEdits" *OCS:Plan* nil)
    (setq current (entget (OCS:assocd "ent" edit nil))
          childCurrent (entget (OCS:assocd "childEnt" edit nil))
          definitionOk (equal (OCS:fieldDefinition current) (OCS:assocd "afterDefinition" edit nil))
          childOk (equal (OCS:fieldDefinition (OCS:assocd "childBefore" edit nil))
                         (OCS:fieldDefinition childCurrent))
          valueOk (equal (OCS:fieldValueSignature (OCS:assocd "childBefore" edit nil))
                         (OCS:fieldValueSignature childCurrent) 1e-9)
          linkOk (OCS:fieldTableLinkOk edit)
          layoutOk (equal (OCS:assocd "layout" edit nil)
                          (OCS:tableLayout (OCS:assocd "table" edit nil)
                            (OCS:requireProp (OCS:assocd "table" edit nil) 'Rows)
                            (OCS:requireProp (OCS:assocd "table" edit nil) 'Columns)) 1e-9))
    (OCS:trace "FIELD_FONT_READBACK" (list "handle" (OCS:assocd "handle" edit "?")
      "table" (OCS:assocd "tableHandle" edit nil) "row" (OCS:assocd "row" edit 0)
      "col" (OCS:assocd "col" edit 0)
      "definitionOk" definitionOk "childOk" childOk "valueOk" valueOk
      "tableLinkOk" linkOk "layoutOk" layoutOk))
    (if (not valueOk)
      (OCS:trace "FIELD_VALUE_MISMATCH" (list "handle" (OCS:assocd "handle" edit "?")
        "child" (OCS:assocd 5 childCurrent nil)
        "before" (OCS:fieldValueSignature (OCS:assocd "childBefore" edit nil))
        "current" (OCS:fieldValueSignature childCurrent))))
    (if (not (and definitionOk childOk valueOk linkOk layoutOk))
      (progn
        (setq ok nil)
        (OCS:unitFailure "HOST" (OCS:assocd "tableHandle" edit "?")
          (strcat "字段 " (OCS:assocd "handle" edit "?") " 再生后代码、关联、数值或布局校验失败")))))
  ok
)

(defun OCS:checkProtectedCell (item / e row col typ state count cell p roots n name ent raw fid formula r status reason)
  (setq e (OCS:assocd "obj" item nil) row (OCS:assocd "row" item 0) col (OCS:assocd "col" item 0))
  (if (not *OCS:TableContentCounts*)
    (setq *OCS:TableContentCounts* (OCS:tableContentInfo e (OCS:requireProp e 'Rows) (OCS:requireProp e 'Columns))))
  (setq count (OCS:tableCellContentCount e row col)
    cell (nth (+ (* row (OCS:assocd "cols" *OCS:TableContentCounts* 0)) col)
      (OCS:assocd "cells" *OCS:TableContentCounts* nil))
    typ (OCS:mustCall 'vla-GetContentType (list e row col))
    state (OCS:mustCall 'vla-GetCellState (list e row col)) status "pass" n 0)
  (foreach p cell (if (= (car p) 344) (setq roots (cons (cdr p) roots))))
  (cond
    ((or (not count) (= count 0)) (setq status "unknown" reason "无法确认完整内容数量"))
    ((not (member typ (list 1 2))) (setq status "unknown" reason "块或未知单元格内容尚未适配完整字体核验"))
    (T
     (while (and (< n count) (= status "pass"))
       (setq name (OCS:mustCall 'vla-GetTextStyle2 (list e row col n)))
       (setq ent (if (and (OCS:stringp name) (/= name "")) (tblobjname "STYLE" name) nil))
       (cond
         ((or (not ent) (not (equal (OCS:assocd 0 (OCS:mustCall 'entget (list ent)) "") "STYLE")))
          (setq status "unknown" reason "单元格文字样式引用缺失"))
         ((not (OCS:styleIsTarget ent)) (setq status "mismatch" reason "单元格引用样式不是目标宋体或大字体非空")))
       (if (= status "pass")
         (progn
           (setq raw (OCS:mustCall 'vla-GetTextString (list e row col n))
             fid (OCS:mustCall 'vla-GetFieldId2 (list e row col n))
             formula (OCS:mustCall 'vla-GetHasFormula (list e row col n)))
           (if (or (not (OCS:stringp raw)) (not (numberp fid))
                   (not (member formula (list :vlax-true :vlax-false))))
             (OCS:fail "单元格只读接口返回不明确，未判定核验通过"))
           (if (or (= typ 2) (/= fid 0) (equal formula :vlax-true) (OCS:containsField raw))
             (if (or (/= count 1) (/= (length roots) 1))
               (setq status "unknown" reason "字段内容缺少可唯一对应的公开字段引用")
               (progn
                 (setq r (OCS:fieldFontStatus (car roots)))
                 (setq status (OCS:assocd "status" r "unknown") reason (OCS:assocd "reason" r nil)))))
           (if (= status "pass")
             (progn
               (setq r (OCS:verifyReadOnlyText raw))
               (setq status (OCS:assocd "status" r "unknown") reason (OCS:assocd "reason" r nil))))))
       (setq n (1+ n)))))
  (list "status" status "reason" (if (= status "pass") "宋体样式与完整公开内容核验通过，保留原关联" reason)
    "state" state "contentType" typ "count" count)
)

;;; 日期：2026-10-14。字段单元格的显示块可能保留独立的 MTEXT 局部字体。
;;; 只读核对 TABLE 的 343 块记录引用；不改写由表格再生生成的 *T 显示缓存。
(defun OCS:tableDisplayText (data / out pair)
  (setq out "")
  (foreach pair data
    (if (= (car pair) 3) (setq out (strcat out (cdr pair)))))
  (foreach pair data
    (if (= (car pair) 1) (setq out (strcat out (cdr pair)))))
  out
)

(defun OCS:tableDisplayFontCheck (obj / data name record ref blockEntry ent item text scan mismatch inspected)
  (setq data (entget (vlax-vla-object->ename obj)) name (OCS:assocd 2 data nil)
        ref (OCS:assocd 343 data nil))
  (if (and (OCS:stringp name) (= (substr (strcase name) 1 2) "*T")
           ref (setq record (tblobjname "BLOCK" name))
           (or (equal ref record)
               (and (OCS:stringp ref)
                    (= (strcase (OCS:assocd 5 (entget record) "")) (strcase ref))))
           (setq blockEntry (tblsearch "BLOCK" name)))
    (progn
      (setq ent (OCS:assocd -2 blockEntry nil) mismatch nil inspected 0)
      (while ent
        (setq item (entget ent))
        (if (= (OCS:assocd 0 item "") "ENDBLK")
          (setq ent nil)
          (progn
            (if (= (OCS:assocd 0 item "") "MTEXT")
              (progn
                (setq inspected (1+ inspected) text (OCS:tableDisplayText item)
                      scan (OCS:NormalizeFontRuns text (OCS:fontTarget)))
                (if (or (OCS:assocd "issues" scan nil)
                        (> (OCS:assocd "changes" scan 0) 0))
                  (setq mismatch (cons (OCS:assocd 5 item "?") mismatch)))))
            (setq ent (entnext ent)))))
      (list "block" name "inspected" inspected "mismatch" (reverse mismatch)))
    nil)
)

(defun OCS:verifyProtectedCells (report / candidates item r saved passed mismatch unknown details resolved
                                      entry match kept removed currentHandle key display checked cache displayMismatch
                                      *OCS:TableContentCounts*)
  (setq candidates (OCS:assocd "protectedCells" *OCS:Plan* nil) passed 0 mismatch 0 unknown 0 removed 0
        displayMismatch 0)
  (foreach item candidates
    (if (not (equal currentHandle (OCS:assocd "handle" item nil)))
      (setq currentHandle (OCS:assocd "handle" item nil) *OCS:TableContentCounts* nil))
    (setq saved *OCS:FailureMessage*)
    (setq r (vl-catch-all-apply 'OCS:checkProtectedCell (list item)))
    (if (vl-catch-all-error-p r) (setq r (list "status" "unknown" "reason" (OCS:errorText r))))
    (setq *OCS:FailureMessage* saved)
    (foreach key (list "handle" "row" "col") (setq r (OCS:putPair r key (OCS:assocd key item nil))))
    (OCS:trace "TABLE_PROTECTED_VERIFY" r)
    (setq details (cons r details))
    (cond
      ((= (OCS:assocd "status" r "") "pass")
       (setq passed (1+ passed) resolved (cons item resolved)))
      ((= (OCS:assocd "status" r "") "mismatch") (setq mismatch (1+ mismatch)))
      (T (setq unknown (1+ unknown)))))
  (foreach entry (OCS:assocd "uncoveredDetail" report nil)
    (setq match nil)
    (if (= (car entry) "PROTECTED_CONTENT")
      (foreach item resolved
        (if (and (equal (cadr entry) (OCS:assocd "handle" item nil))
                 (member (caddr entry) (OCS:assocd "reasons" item nil))) (setq match T))))
    (if match (setq removed (1+ removed)) (setq kept (cons entry kept))))
  (setq report (OCS:putPair report "uncovered" (- (OCS:assocd "uncovered" report 0) removed)))
  (setq report (OCS:putPair report "uncoveredDetail" (reverse kept)))
  (setq report (OCS:putPair report "tableProtectedChecked" (not (null candidates))))
  (setq report (OCS:putPair report "tableProtectedPassed" passed))
  (setq report (OCS:putPair report "tableProtectedMismatch" mismatch))
  (setq report (OCS:putPair report "tableProtectedUnknown" unknown))
  (foreach item candidates
    (setq key (OCS:assocd "handle" item nil))
    (if (and key (not (member key checked)))
      (progn
        (setq checked (cons key checked)
              cache (OCS:tableDisplayFontCheck (OCS:assocd "obj" item nil)))
        (if cache
          (progn
            (OCS:trace "TABLE_DISPLAY_VERIFY" (list "handle" key "block"
              (OCS:assocd "block" cache "") "mtext" (OCS:assocd "inspected" cache 0)
              "mismatch" (OCS:assocd "mismatch" cache nil)))
            (foreach display (OCS:assocd "mismatch" cache nil)
              (setq displayMismatch (1+ displayMismatch))
              (setq report (OCS:putPair report "uncovered" (1+ (OCS:assocd "uncovered" report 0))))
              (setq report (OCS:putPair report "uncoveredDetail"
                (append (OCS:assocd "uncoveredDetail" report nil)
                  (list (list "TABLE_DISPLAY_FONT" key display)))))))))))
  (setq report (OCS:putPair report "tableDisplayMismatch" displayMismatch))
  (OCS:putPair report "tableProtectedDetails" (reverse details))
)

(defun OCS:tableReadCell (e row col / state typ merge label edits partial n count raw new fid formula changes edit planned)
  (setq label (strcat "单元格[" (itoa row) "," (itoa col) "]")
        edits nil partial nil changes 0)
  (OCS:trace "TABLE_CELL" (list row col))
  (setq merge (OCS:tableMerge e row col))
  (if (not (and merge (or (/= row (car merge)) (/= col (nth 2 merge)))))
    (progn
      (setq state (OCS:mustCall 'vla-GetCellState (list e row col)))
      (setq typ (OCS:mustCall 'vla-GetContentType (list e row col)))
      (cond
        ((equal (OCS:mustCall 'vla-IsEmpty (list e row col)) :vlax-true) nil)
        ((or (/= 0 (logand state 31)) (/= typ 1))
         (setq partial (list (strcat label "：链接、锁定、字段或块内容保持原状"))))
        (T
          (setq count (OCS:tableCellContentCount e row col))
          (if (or (null count) (= count 0))
            (progn
              (setq partial (list (strcat label "：无法确认完整内容数量，局部字体保持原状")))
              (OCS:trace "TABLE_CONTENT_COUNT_UNKNOWN" (list "row" row "col" col)))
            (progn
              (OCS:trace "TABLE_CONTENT_COUNT" (list "row" row "col" col "count" count))
              (setq n 0)
              (while (< n count)
                (setq raw (OCS:tableGetText e row col n))
                (if (vl-catch-all-error-p raw)
                  (OCS:fail (strcat label " 内容项 " (itoa n) " 读取失败：" (vl-catch-all-error-message raw))))
                (if (not (OCS:stringp raw)) (OCS:fail (strcat label " 未返回字符串")))
                (setq fid (OCS:mustCall 'vla-GetFieldId2 (list e row col n)))
                (setq formula (OCS:mustCall 'vla-GetHasFormula (list e row col n)))
                (if (or (/= fid 0) (equal formula :vlax-true) (OCS:containsField raw))
                  (setq partial (cons (strcat label "：字段或公式内容保持原状") partial))
                  (progn
                    (setq new (OCS:NormalizeFontRuns raw (OCS:fontTarget)))
                    (if (OCS:assocd "issues" new nil) (OCS:fail (strcat label " 字体格式不完整")))
                    (if (> (OCS:assocd "changes" new 0) 0)
                      (progn
                        (setq planned (OCS:planTableTextEdit e row col n raw new))
                        (if (setq edit (OCS:assocd "edit" planned nil))
                          (setq edits (cons edit edits) changes (+ changes (OCS:assocd "changes" new 0)))
                          (setq partial (cons (strcat label "：" (OCS:assocd "reason" planned "无法安全写入")) partial)))))))
                (setq n (1+ n)))))))))
  (list "edits" (reverse edits) "partial" partial "changes" changes)
)


(defun OCS:errorText (r)
  (if *OCS:FailureMessage* *OCS:FailureMessage* (vl-catch-all-error-message r))
)
(defun OCS:verifyFontWrite (res / name r cleanup)
  (setq name (OCS:tempStyleName) *OCS:ProbeStyle* name)
  (setq r (vl-catch-all-apply 'OCS:probeFontBody (list res name)))
  (if (vl-catch-all-error-p r) (setq r (OCS:addProblem res "error" (OCS:errorText r))))
  (if (and (equal *OCS:ConversionMode* 'fast) (not (OCS:hasError r)))
    (setq *OCS:ProbeRegenPending* T)
    (progn
      (setq cleanup (vl-catch-all-apply 'OCS:deleteStyleIfExists (list name)))
      (if (or (vl-catch-all-error-p cleanup) (tblobjname "STYLE" name))
        (setq r (OCS:addProblem r "error" "临时字体样式清理失败"))
        (setq *OCS:ProbeStyle* nil))))
  r
)
(defun OCS:hasPlannedWrites ( / needed st ent)
  (setq needed (or (not (null (OCS:assocd "targets" *OCS:Plan* nil)))
                   (not (null (OCS:assocd "fieldEdits" *OCS:Plan* nil)))))
  (foreach st (OCS:assocd "styles" *OCS:Plan* nil)
    (setq ent (tblobjname "STYLE" (OCS:assocd "name" st "")))
    (if (or (not ent) (not (OCS:styleIsTarget ent))) (setq needed T)))
  needed
)
(defun OCS:recoverReport (report / r)
  (setq r (vl-catch-all-apply 'OCS:Rollback nil))
  (OCS:trace "RECOVERY_RESULT" (if (vl-catch-all-error-p r) (vl-catch-all-error-message r) r))
  (if (and (not (vl-catch-all-error-p r)) r)
    (OCS:putPair report "status" "失败已回滚")
    (progn
      (setq report (OCS:putPair report "recoverFailed" 1))
      (setq report (OCS:appendError report "RECOVERY" "自动恢复未通过校验，请检查原图与撤销记录"))
      (OCS:putPair report "status" "恢复失败")))
)
(defun OCS:runStats (report styles hosts / stats key)
  (setq stats (OCS:assocd "stats" *OCS:Plan* nil))
  (foreach key (list "attribs" "blocks" "xrefBlocks" "displayBlocks" "nonTextExcluded")
    (setq report (OCS:putPair report key (OCS:assocd key stats 0))))
  (if (equal *OCS:ConversionMode* 'fast)
    (foreach key '("geometrySkipped" "styleText" "scanFallbacks" "nativeFiltered" "emptyBlockRefs" "compactReads" "emptyRefCacheHits")
      (setq report (OCS:putPair report key (OCS:assocd key stats 0)))))
  (if *OCS:ConversionMode*
    (setq report (OCS:putPair report "conversionMode" (if (equal *OCS:ConversionMode* 'styles) "styles" "fast"))))
  (OCS:reportSet report
    (list (cons "stylesScanned" (length (OCS:assocd "styles" *OCS:Plan* nil)))
          (cons "stylesModified" (OCS:assocd "modified" styles 0))
          (cons "stylesXref" (length (OCS:assocd "xrefStyle" *OCS:Plan* nil)))
          (cons "stylesShape" (length (OCS:assocd "shape" *OCS:Plan* nil)))
          (cons "hostsScanned" (length (OCS:assocd "hosts" *OCS:Plan* nil)))
          (cons "fontRunsChanged" (OCS:assocd "changes" hosts 0))
          (cons "tableContents" (OCS:assocd "contents" hosts (OCS:assocd "tableContents" hosts 0)))
          (cons "uncovered" (OCS:assocd "unknown" stats 0))
          (cons "uncoveredDetail" (OCS:assocd "skipped" stats nil))))
)

;;; 加载提示（防御式：版本号取不到时不触发 strcat 类型错误）
;;; =====================================================================


;; 日期：2026-10-13。只读扩展字典，不能调用会创建字典的 GetExtensionDictionary。
(defun OCS:hasFieldDictionary (obj / e ext)
  (setq e (entget (vlax-vla-object->ename obj)) ext (OCS:assocd 360 e nil))
  (and ext (dictsearch ext "ACAD_FIELD"))
)
(defun OCS:nonFontXdata (e / out pair app)
  (setq out nil)
  (foreach pair e
    (if (= (car pair) -3)
      (foreach app (cdr pair)
        ;; ACAD 中的字体名/字体位由 SetFont 维护，其余应用扩展数据原样比较。
        (if (/= (strcase (car app)) "ACAD") (setq out (cons app out))))))
  (reverse out)
)
(defun OCS:colorSnapshot (color)
  (list (vla-get-ColorMethod color) (vla-get-ColorIndex color)
        (vla-get-Red color) (vla-get-Green color) (vla-get-Blue color)
        (vla-get-BookName color) (vla-get-ColorName color))
)
(defun OCS:readbackOneHost (target / ok e edit)
  (setq ok T)
    (setq e (OCS:assocd "obj" target nil))
    (if (not (equal (OCS:assocd "before" target nil) (OCS:hostSnapshot e) 1e-9)) (setq ok nil))
    (if (= (OCS:assocd "kind" target "") "table")
      (progn
        (foreach edit (OCS:assocd "edits" target nil)
          (if (not (OCS:tableEditMatches e edit T))
            (setq ok nil)))
        (if (or (not (equal (OCS:assocd "suppressed" target nil) (vla-get-RegenerateTableSuppressed e)))
                (not (equal (OCS:assocd "layout" target nil)
                  (OCS:tableLayout e (OCS:assocd "rows" target 0) (OCS:assocd "cols" target 0)) 1e-9)))
          (setq ok nil)))
      (if (not (equal (OCS:assocd "newText" target "")
            (OCS:assocd "text" (OCS:ReadHost (OCS:assocd "host" target nil)) ""))) (setq ok nil)))
  ok
)

(defun OCS:readbackHosts ( / ok target r id)
  (setq ok T)
  (foreach target (OCS:assocd "targets" *OCS:Plan* nil)
    (setq id (OCS:assocd "handle" (OCS:assocd "host" target nil) "?")
          r (OCS:unitCall "HOST" id 'OCS:readbackOneHost (list target)))
    (if (or (not r) (and (OCS:consp r) (OCS:assocd "error" r nil)))
      (progn (setq ok nil)
        (OCS:unitFailure "HOST" id "再生后文字内容或非字体参数与计划不一致"))))
  (list "ok" ok "error" (if ok nil "再生后文字内容或非字体参数与计划不一致"))
)

(if (and (boundp '*OCS:Version*) *OCS:Version*)
(princ (strcat "\n一键统一宋体 v" *OCS:Version*
                 " 已加载。输入 YJST 转换，YJSTCHECK 核查，YJSTLOG 查看日志路径。"
                 "\n诊断标识：" *OCS:DiagnosticsVersion*))
  (princ "\n一键统一宋体已加载。输入 YJST 执行。")
)
(princ)
