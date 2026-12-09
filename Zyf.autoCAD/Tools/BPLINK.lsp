;; BPLINK | 2026-12-09
;; 在模型空间依次连接静态图块，按中心线与外框的交点收口。

(defun bplink:dxf (key data fallback / entry)
  (if (setq entry (assoc key data)) (cdr entry) fallback)
)

(defun bplink:cross (a b)
  (- (* (car a) (cadr b)) (* (cadr a) (car b)))
)

(defun bplink:dot (a b)
  (+ (* (car a) (car b)) (* (cadr a) (cadr b)))
)

(defun bplink:valid-parameters (values tolerance / result value)
  (foreach value values
    (if (<= (- tolerance) value (+ 1.0 tolerance))
      (setq result (cons (max 0.0 (min 1.0 value)) result))
    )
  )
  result
)

;; 返回从 p 到 q 与边 a-b 相交的参数。共线时返回重叠区间端点。
(defun bplink:edge-hits (p q a b eps / d e offset len edge-len den ptol etol first last)
  (setq d (mapcar '- q p)
        e (mapcar '- b a)
        len (distance p q)
        edge-len (distance a b)
        offset (mapcar '- a p)
        den (bplink:cross d e))
  (if (and (> len eps) (> edge-len eps))
    (progn
      (setq ptol (/ eps len)
            etol (/ eps edge-len))
      (cond
        ((> (abs den) (* 1e-14 len edge-len))
         (if (<= (- etol) (/ (bplink:cross offset d) den) (+ 1.0 etol))
           (bplink:valid-parameters (list (/ (bplink:cross offset e) den)) ptol)
         )
        )
        ((and (<= (abs (bplink:cross d offset)) (* eps len))
              (<= (abs (bplink:cross d (mapcar '- b p))) (* eps len)))
         (setq first (/ (bplink:dot offset d) (* len len))
               last (/ (bplink:dot (mapcar '- b p) d) (* len len)))
         (if (<= (max 0.0 (min first last)) (+ (min 1.0 (max first last)) ptol))
           (list (max 0.0 (min 1.0 (min first last)))
                 (max 0.0 (min 1.0 (max first last))))
         )
        )
      )
    )
  )
)

(defun bplink:circle-hits (p q center radius eps / d offset len perpendicular foot half)
  (setq d (mapcar '- q p)
        offset (mapcar '- center p)
        len (distance p q))
  (if (> len eps)
    (progn
      (setq perpendicular (/ (abs (bplink:cross d offset)) len)
            foot (/ (bplink:dot d offset) (* len len)))
      (cond
        ((> perpendicular (+ radius eps)) nil)
        ((<= (abs (- radius perpendicular)) eps)
         (bplink:valid-parameters (list foot) (/ eps len))
        )
        (t
         (setq half (/ (sqrt (* (- radius perpendicular) (+ radius perpendicular))) len))
         (bplink:valid-parameters (list (- foot half) (+ foot half)) (/ eps len))
        )
      )
    )
  )
)

(defun bplink:polygon-location (point edges eps / inside on-edge edge a b d offset len x y)
  (setq x (car point) y (cadr point))
  (foreach edge edges
    (setq a (car edge) b (cadr edge)
          d (mapcar '- b a)
          offset (mapcar '- point a)
          len (distance a b))
    (cond
      ((and (<= (abs (bplink:cross d offset)) (* eps len))
            (<= (- (* eps len)) (bplink:dot d offset) (+ (* len len) (* eps len))))
       (setq on-edge T)
      )
      ((and (not (eq (> (cadr a) y) (> (cadr b) y)))
            (< x (+ (car a) (* (car d) (/ (- y (cadr a)) (cadr d))))))
       (setq inside (not inside))
      )
    )
  )
  (cond (on-edge 'edge) (inside 'inside) (t 'outside))
)

(defun bplink:simple-polygon-p (edges eps / rest others first-edge edge hits hit expected tolerance valid)
  (setq rest edges first-edge T valid T)
  (while (and valid rest)
    (setq edge (car rest)
          others (cdr rest)
          tolerance (/ eps (distance (car edge) (cadr edge))))
    (while (and valid others)
      (setq hits (bplink:edge-hits (car edge) (cadr edge) (caar others) (cadar others) eps)
            expected (cond ((eq others (cdr rest)) 1.0)
                           ((and first-edge (null (cdr others))) 0.0)))
      (foreach hit hits
        (if (or (null expected) (> (abs (- hit expected)) tolerance))
          (setq valid nil)
        )
      )
      (setq others (cdr others))
    )
    (setq first-edge nil rest (cdr rest))
  )
  valid
)

(defun bplink:polygon-outline (data / points item a b next edges low high eps z center valid)
  (foreach item data
    (if (= 10 (car item))
      (setq points (cons (list (cadr item) (caddr item)) points))
    )
  )
  (setq points (reverse points))
  (cond
    ((< (length points) 3) "闭合多段线的有效顶点不足")
    (t
     (setq low (car points) high low)
     (foreach a (cdr points)
       (setq low (mapcar 'min low a) high (mapcar 'max high a))
     )
     (setq eps (max 1e-9 (* 1e-12 (distance low high))
                    (* 2e-15 (max (abs (car low)) (abs (cadr low)) (abs (car high)) (abs (cadr high))))))
     ;; 有些块把首点重复存为末点，闭合时仍只计算一次。
     (if (equal (car points) (last points) eps)
       (setq points (reverse (cdr (reverse points))))
     )
     (setq valid (>= (length points) 3)
           next (append (cdr points) (list (car points))))
     (foreach a points
       (setq b (car next) next (cdr next))
       (if (<= (distance a b) eps) (setq valid nil))
       (setq edges (cons (list a b) edges))
     )
     (setq edges (reverse edges)
           center (mapcar '(lambda (a b) (/ (+ a b) 2.0)) low high)
           z (bplink:dxf 38 data 0.0))
     (cond
       ((or (not valid) (not (bplink:simple-polygon-p edges eps))) "多段线外框退化或自交")
       ((not (eq (bplink:polygon-location center edges eps) 'inside)) "外框的包围盒中心不在内部")
       (t (list 'polygon (append center (list z)) edges (distance low high)))
     )
    )
  )
)

(defun bplink:layer-visible-p (name / layer)
  (setq layer (tblsearch "LAYER" name))
  (and layer
       (>= (bplink:dxf 62 layer 7) 0)
       (= 0 (logand (bplink:dxf 70 layer 0) 1)))
)

(defun bplink:output-layer-p (name / layer)
  (setq layer (tblsearch "LAYER" name))
  (and (bplink:layer-visible-p name)
       (= 0 (logand (bplink:dxf 70 layer 0) 4)))
)

(defun bplink:normal-xy-p (data)
  (equal (bplink:dxf 210 data '(0.0 0.0 1.0)) '(0.0 0.0 1.0) 1e-12)
)

(defun bplink:closed-p (data)
  (/= 0 (logand (bplink:dxf 70 data 0) 1))
)

(defun bplink:outline (data / kind center radius)
  (setq kind (bplink:dxf 0 data ""))
  (if (and (bplink:normal-xy-p data) (= (bplink:dxf 39 data 0.0) 0.0))
    (cond
      ((= kind "CIRCLE")
       (setq center (bplink:dxf 10 data nil) radius (bplink:dxf 40 data 0.0))
       (if (and center (> radius 0.0)) (list 'circle center radius (* 2.0 radius)))
      )
      ((and (= kind "LWPOLYLINE") (bplink:closed-p data)
            (not (vl-some '(lambda (item) (and (= (car item) 42) (/= (cdr item) 0.0))) data)))
       (bplink:polygon-outline data)
      )
    )
  )
)

(defun bplink:clipped-p (data / dictionary filter)
  (and (setq dictionary (bplink:dxf 360 data nil))
       (setq filter (dictsearch dictionary "ACAD_FILTER"))
       (dictsearch (bplink:dxf -1 filter nil) "SPATIAL"))
)

;; frame 保存定义基点、插入点、三轴缩放及旋转的余弦、正弦。
(defun bplink:to-world (point frame / base insertion scale x y cosine sine)
  (setq base (car frame) insertion (cadr frame) scale (caddr frame)
        x (* (car scale) (- (car point) (car base)))
        y (* (cadr scale) (- (cadr point) (cadr base)))
        cosine (cadddr frame) sine (nth 4 frame))
  (list (+ (car insertion) (- (* x cosine) (* y sine)))
        (+ (cadr insertion) (+ (* x sine) (* y cosine)))
        (+ (caddr insertion) (* (caddr scale) (- (caddr point) (caddr base)))))
)

(defun bplink:to-local-xy (point frame / base insertion scale x y cosine sine)
  (setq base (car frame) insertion (cadr frame) scale (caddr frame)
        x (- (car point) (car insertion)) y (- (cadr point) (cadr insertion))
        cosine (cadddr frame) sine (nth 4 frame))
  (list (+ (car base) (/ (+ (* x cosine) (* y sine)) (car scale)))
        (+ (cadr base) (/ (- (* y cosine) (* x sine)) (cadr scale))))
)

(defun bplink:to-root (point frames / frame)
  (foreach frame frames (setq point (bplink:to-world point frame)))
  point
)

(defun bplink:to-leaf-xy (point frames / frame local)
  (foreach frame (reverse frames)
    (setq local (bplink:to-local-xy point frame)
          point (append local '(0.0)))
  )
  local
)

(defun bplink:reference (data / name block scale angle)
  (setq name (bplink:dxf 2 data "")
        block (tblsearch "BLOCK" name)
        scale (list (bplink:dxf 41 data 1.0) (bplink:dxf 42 data 1.0) (bplink:dxf 43 data 1.0)))
  (cond
    ((or (null block) (/= 0 (logand 28 (bplink:dxf 70 block 0)))) "块定义不可用或属于外部参照")
    ((or (> (bplink:dxf 70 data 1) 1) (> (bplink:dxf 71 data 1) 1)) "暂不处理阵列块")
    ((not (bplink:normal-xy-p data)) "只处理平行于世界 XY 面的块参照")
    ((vl-some '(lambda (factor) (= factor 0.0)) scale) "块缩放退化")
    ((bplink:clipped-p data) "暂不处理带裁剪边界的块")
    (t
     ;; 组码 2 指向参照实际使用的定义，也适用于已有求值定义的动态块。
     (setq angle (bplink:dxf 50 data 0.0))
     (list block
           (list (bplink:dxf 10 block '(0.0 0.0 0.0))
                 (bplink:dxf 10 data '(0.0 0.0 0.0))
                 scale (cos angle) (sin angle)))
    )
  )
)

(defun bplink:merge-bounds (left right)
  (if left
    (list (mapcar 'min (car left) (car right)) (mapcar 'max (cadr left) (cadr right)))
    right
  )
)

(defun bplink:points-bounds (points frames / point mapped result)
  (foreach point points
    (setq mapped (bplink:to-root point frames)
          result (bplink:merge-bounds result (list mapped mapped)))
  )
  result
)

(defun bplink:box-bounds (bounds frames / low high x y z points)
  (setq low (car bounds) high (cadr bounds))
  (foreach x (list (car low) (car high))
    (foreach y (list (cadr low) (cadr high))
      (foreach z (list (caddr low) (caddr high))
        (setq points (cons (list x y z) points))
      )
    )
  )
  (bplink:points-bounds points frames)
)

(defun bplink:outline-bounds (outline frames / center mapped radius dx dy reach edge points)
  (setq center (cadr outline))
  (if (eq (car outline) 'circle)
    (progn
      (setq mapped (bplink:to-root center frames)
            radius (caddr outline)
            dx (mapcar '- (bplink:to-root (mapcar '+ center (list radius 0.0 0.0)) frames) mapped)
            dy (mapcar '- (bplink:to-root (mapcar '+ center (list 0.0 radius 0.0)) frames) mapped)
            reach (mapcar '(lambda (x y) (sqrt (+ (* x x) (* y y)))) dx dy))
      (list (mapcar '- mapped reach) (mapcar '+ mapped reach))
    )
    (progn
      (foreach edge (caddr outline)
        (setq points (cons (append (car edge) (list (caddr center))) points))
      )
      (bplink:points-bounds points frames)
    )
  )
)

(defun bplink:entity-box (entity / low high)
  (vla-GetBoundingBox (vlax-ename->vla-object entity) 'low 'high)
  (if (and low high)
    (list (vlax-safearray->list low) (vlax-safearray->list high))
  )
)

(defun bplink:read-geometry (entity data frames / kind outline bounds)
  (setq kind (bplink:dxf 0 data "") outline (bplink:outline data))
  (cond
    ((eq (type outline) 'LIST)
     (list (cons 'bounds (bplink:outline-bounds outline frames))
           (cons 'outline outline)
           (cons 'frames frames))
    )
    ((eq (type outline) 'STR) outline)
    ((= kind "LINE")
     (setq bounds (bplink:points-bounds (list (bplink:dxf 10 data nil) (bplink:dxf 11 data nil)) frames))
     (list (cons 'bounds bounds))
    )
    ((member kind '("ARC" "CIRCLE" "ELLIPSE" "LWPOLYLINE" "POLYLINE" "SPLINE"
                    "HATCH" "SOLID" "TRACE" "REGION" "WIPEOUT" "ACAD_PROXY_ENTITY"))
     (setq bounds (vl-catch-all-apply 'bplink:entity-box (list entity)))
     (if (or (null bounds) (vl-catch-all-error-p bounds))
       (strcat "无法读取图元范围 " kind " [" (bplink:dxf 5 data "?") "]")
       (list (cons 'bounds (bplink:box-bounds bounds frames)))
     )
    )
  )
)

(defun bplink:walk-block (block reference-layer frames path / entity data layer child reference shapes reason)
  (setq entity (bplink:dxf -2 block nil))
  (while (and entity (null reason))
    (setq data (entget entity))
    (if (or (null data) (= "ENDBLK" (bplink:dxf 0 data "")))
      (setq entity nil)
      (progn
        (setq layer (bplink:dxf 8 data "0"))
        (if (= layer "0") (setq layer reference-layer))
        (if (and (= 0 (bplink:dxf 60 data 0)) (bplink:layer-visible-p layer))
          (if (= "INSERT" (bplink:dxf 0 data ""))
            (progn
              (setq child (bplink:dxf 2 data "")
                    reference (bplink:reference data))
              (cond
                ((member (strcase child) path)
                 (setq reason (strcat "块定义循环引用 [" child "]")))
                ((eq (type reference) 'STR)
                 (setq reason (strcat "嵌套块 [" child "] " reference)))
                (t
                 (setq child (bplink:walk-block (car reference) layer
                               (cons (cadr reference) frames) (cons (strcase child) path)))
                 (if (eq (type child) 'STR)
                   (setq reason child)
                   (setq shapes (append child shapes))
                 )
                )
              )
            )
            (progn
              (setq child (bplink:read-geometry entity data frames))
              (cond
                ((eq (type child) 'STR) (setq reason child))
                (child (setq shapes (cons child shapes)))
              )
            )
          )
        )
        (setq entity (entnext entity))
      )
    )
  )
  (if reason reason shapes)
)

(defun bplink:bounds-enclose-p (outer inner eps)
  (and (vl-every '(lambda (a b) (<= a (+ b eps))) (car outer) (car inner))
       (vl-every '(lambda (a b) (>= a (- b eps))) (cadr outer) (cadr inner)))
)

(defun bplink:select-outline (shapes / shape whole low high eps exact outline)
  (foreach shape shapes
    (setq whole (bplink:merge-bounds whole (cdr (assoc 'bounds shape))))
  )
  (setq low (car whole) high (cadr whole)
        eps (max 1e-9 (* 1e-12 (distance low high))
                 (* 2e-15 (apply 'max (mapcar 'abs (append low high))))))
  (foreach shape shapes
    (if (and (assoc 'outline shape) (bplink:bounds-enclose-p (cdr (assoc 'bounds shape)) whole eps))
      (setq exact (cons shape exact))
    )
  )
  (cond
    ((and exact (null (cdr exact))) (car exact))
    ((> (- (caddr high) (caddr low)) eps) "块内可见图形不在同一标高")
    ((or (<= (- (car high) (car low)) eps) (<= (- (cadr high) (cadr low)) eps))
     "可见图形范围退化，无法确定收口")
    (t
     (setq outline
       (bplink:polygon-outline
         (list (cons 38 (caddr low))
               (list 10 (car low) (cadr low)) (list 10 (car high) (cadr low))
               (list 10 (car high) (cadr high)) (list 10 (car low) (cadr high)))))
     (if (eq (type outline) 'STR)
       outline
       (list (cons 'outline outline) (cons 'bounds whole) '(approximate . T))
     )
    )
  )
)

(defun bplink:read-block (entity / data reference frame shapes selected outline frames bounds)
  (setq data (entget entity) reference (bplink:reference data))
  (if (eq (type reference) 'STR)
    reference
    (progn
      (setq shapes (bplink:walk-block (car reference) (bplink:dxf 8 data "0") nil
                                     (list (strcase (bplink:dxf 2 data "")))))
      (cond
        ((eq (type shapes) 'STR) shapes)
        ((null shapes) "未找到可用于收口的可见图形")
        (t
         (setq selected (bplink:select-outline shapes))
         (if (eq (type selected) 'STR)
           selected
           (progn
             (setq frame (cadr reference)
                   outline (cdr (assoc 'outline selected))
                   frames (append (cdr (assoc 'frames selected)) (list frame))
                   bounds (bplink:box-bounds (cdr (assoc 'bounds selected)) (list frame)))
             (list (cons 'outline outline)
                   (cons 'frames frames)
                   (cons 'center (bplink:to-root (cadr outline) frames))
                   (cons 'extent (distance (car bounds) (cadr bounds)))
                   (cons 'approximate (cdr (assoc 'approximate selected))))
           )
         )
        )
      )
    )
  )
)

(defun bplink:location (point outline eps / delta)
  (if (eq (car outline) 'circle)
    (progn
      (setq delta (- (distance point (list (car (cadr outline)) (cadr (cadr outline)))) (caddr outline)))
      (cond ((<= (abs delta) eps) 'edge) ((< delta 0.0) 'inside) (t 'outside))
    )
    (bplink:polygon-location point (caddr outline) eps)
  )
)

(defun bplink:outline-hits (p q outline eps / center edge result)
  (if (eq (car outline) 'circle)
    (progn
      (setq center (cadr outline))
      (bplink:circle-hits p q (list (car center) (cadr center)) (caddr outline) eps)
    )
    (progn
      (foreach edge (caddr outline)
        (setq result (append (bplink:edge-hits p q (car edge) (cadr edge) eps) result))
      )
      result
    )
  )
)

(defun bplink:local-eps (eps frames / frame scale)
  (foreach frame frames
    (setq scale (caddr frame)
          eps (/ eps (min (abs (car scale)) (abs (cadr scale)))))
  )
  eps
)

(defun bplink:solve (left right / ca cb delta len eps fa fb oa ob ea eb a1 a2 b1 b2 hits-a hits-b ta tb)
  (setq ca (cdr (assoc 'center left))
        cb (cdr (assoc 'center right))
        delta (list (- (car cb) (car ca)) (- (cadr cb) (cadr ca)) 0.0)
        len (distance '(0.0 0.0 0.0) delta)
        eps (max 1e-6 (* 1e-12 (max len (cdr (assoc 'extent left)) (cdr (assoc 'extent right))))
                 (* 2e-15 (apply 'max (mapcar 'abs (append ca cb))))))
  (cond
    ((> (abs (- (caddr ca) (caddr cb))) eps) "两个外框不在同一标高")
    ((<= len eps) "图块中心重合")
    (t
     (setq fa (cdr (assoc 'frames left)) fb (cdr (assoc 'frames right))
           oa (cdr (assoc 'outline left)) ob (cdr (assoc 'outline right))
           ea (bplink:local-eps eps fa) eb (bplink:local-eps eps fb)
           a1 (bplink:to-leaf-xy ca fa) a2 (bplink:to-leaf-xy cb fa)
           b1 (bplink:to-leaf-xy ca fb) b2 (bplink:to-leaf-xy cb fb))
     (cond
       ((or (not (eq 'inside (bplink:location a1 oa ea)))
            (not (eq 'inside (bplink:location b2 ob eb)))) "外框在当前缩放下退化或无法确定内部中心")
       ((or (not (eq 'outside (bplink:location a2 oa ea)))
            (not (eq 'outside (bplink:location b1 ob eb)))) "有一个块中心落在另一块外框内或边界上")
       (t
        (setq hits-a (bplink:outline-hits a1 a2 oa ea)
              hits-b (bplink:outline-hits b1 b2 ob eb))
        (cond
          ((or (null hits-a) (null hits-b)) "中心线与外框缺少有效交点")
          ((progn
             (setq ta (apply 'max hits-a) tb (apply 'min hits-b))
             (<= (* (- tb ta) len) eps))
           "两块之间没有可画的外部间距"
          )
          (t (list (mapcar '+ ca (mapcar '(lambda (value) (* ta value)) delta))
                   (mapcar '+ ca (mapcar '(lambda (value) (* tb value)) delta))))
        )
       )
     )
    )
  )
)

(defun bplink:block-entry (entity / geometry)
  (setq geometry (vl-catch-all-apply 'bplink:read-block (list entity)))
  (if (vl-catch-all-error-p geometry) (setq geometry (vl-catch-all-error-message geometry)))
  (cons entity geometry)
)

(defun bplink:entry-display-point (entry / entity geometry center)
  (setq entity (car entry) geometry (cdr entry))
  (setq center
    (if (eq (type geometry) 'LIST)
      (cdr (assoc 'center geometry))
      (trans (bplink:dxf 10 (entget entity) '(0.0 0.0 0.0)) entity 0)
    )
  )
  (trans center 0 2)
)

(defun bplink:rank-before-p (left right)
  (cond
    ((/= (car left) (car right)) (< (car left) (car right)))
    ((/= (cadr left) (cadr right)) (< (cadr left) (cadr right)))
    (t (< (caddr left) (caddr right)))
  )
)

(defun bplink:rank-box (selection prior dx dy / horizontal x-sign y-sign index entity entry point x y ranked)
  (setq horizontal (>= (abs dx) (abs dy))
        x-sign (if (< dx 0.0) -1.0 1.0)
        y-sign (if (< dy 0.0) -1.0 1.0)
        index 0)
  (while (< index (sslength selection))
    (setq entity (ssname selection (if (> index 32767) (float index) index)))
    (if (and entity (not (assoc entity prior)))
      (progn
        (setq entry (bplink:block-entry entity)
              point (bplink:entry-display-point entry)
              x (* x-sign (car point))
              y (* y-sign (cadr point))
              ranked (cons (if horizontal (list x y index entry) (list y x index entry)) ranked))
      )
    )
    (setq index (1+ index))
  )
  ;; 选择集索引打破正副坐标完全相同的并列，防止排序丢块。
  (mapcar 'cadddr (vl-sort ranked 'bplink:rank-before-p))
)

(defun bplink:pick-box (prior / first other start end dx dy selection result)
  (cond
    ((not (setq first (getpoint "\n框选第一个角点: "))) nil)
    ((not (setq other (getcorner first "\n框选对角点: "))) nil)
    (t
     (setq start (trans first 1 2) end (trans other 1 2)
           dx (- (car end) (car start))
           dy (- (cadr end) (cadr start)))
     (if (or (equal dx 0.0 1e-10) (equal dy 0.0 1e-10))
       (princ "\n框选范围没有宽度或高度，请重选。")
       (progn
         (setq selection (ssget (if (< dx 0.0) "_C" "_W") first other
                                '((0 . "INSERT") (410 . "Model"))))
         (if selection (setq result (bplink:rank-box selection prior dx dy)))
         (if result
           (princ (strcat "\n已追加 " (itoa (length result)) " 个图块，按屏幕"
                          (if (>= (abs dx) (abs dy))
                            (if (< dx 0.0) "从右到左" "从左到右")
                            (if (< dy 0.0) "从上到下" "从下到上"))
                          "排序。"))
           (princ "\n框内没有新增图块。")
         )
       )
     )
    )
  )
  result
)

(defun bplink:pick-blocks (/ picked entity data blocks entry finished errno)
  (while (not finished)
    (initget "F")
    (setq picked (entsel (strcat "\n选择第 " (itoa (1+ (length blocks))) " 个图块 [框选(F)/回车完成]: ")))
    (cond
      ((eq (type picked) 'STR)
       (foreach entry (bplink:pick-box blocks)
         (setq blocks (cons entry blocks))
       )
      )
      ((null picked)
       (setq errno (getvar "ERRNO"))
       (cond
         ((= errno 7) (princ "\n未点到对象，请重选或输入 F 框选。"))
         ((member errno '(0 52)) (setq finished T))
         (t (setq finished T blocks nil)
            (princ (strcat "\n无法继续选择，ERRNO = " (itoa errno) "。")))
       )
      )
      (t
       (setq entity (car picked) data (entget entity))
       (cond
         ((or (/= "INSERT" (bplink:dxf 0 data "")) (/= "Model" (bplink:dxf 410 data "")))
          (princ "\n请点选模型空间中的图块。")
         )
         ((eq entity (caar blocks)) (princ "\n已选中这个图块，请点下一个。"))
         (t
          (setq entry (assoc entity blocks))
          (setq blocks (cons (if entry entry (bplink:block-entry entity)) blocks))
         )
       )
      )
    )
  )
  (reverse blocks)
)

(defun bplink:block-label (entity index / data)
  (setq data (entget entity))
  (strcat (itoa index) " [" (bplink:dxf 2 data "?") " / " (bplink:dxf 5 data "?") "]")
)

(defun bplink:plan (blocks / index entry entity previous-entity value left result segments skipped)
  (setq index 0 skipped 0)
  (foreach entry blocks
    (setq index (1+ index) entity (car entry) value (cdr entry))
    (if (and (eq (type value) 'LIST) (cdr (assoc 'approximate value)))
      (princ (strcat "\n注意 " (bplink:block-label entity index) " 使用可见图形包围框近似收口。"))
    )
    (if left
      (progn
        (setq result
          (cond
            ((eq (type left) 'STR) (strcat "第 " (itoa (1- index)) " 个块: " left))
            ((eq (type value) 'STR) (strcat "第 " (itoa index) " 个块: " value))
            (t (bplink:solve left value))))
        (if (eq (type result) 'STR)
          (progn
            (setq skipped (1+ skipped))
            (princ (strcat "\n跳过 " (bplink:block-label previous-entity (1- index))
                           " -> " (bplink:block-label entity index) "，" result "。"))
          )
          (setq segments (cons result segments))
        )
      )
    )
    (setq left value previous-entity entity)
  )
  (list (reverse segments) skipped)
)

(defun bplink:undo-ready-p (/ flags)
  (setq flags (getvar "UNDOCTL"))
  (and (/= 0 (logand flags 1)) (= 0 (logand flags 10)))
)

(defun bplink:coords (segment / start end coordinates)
  (setq start (car segment) end (cadr segment)
        coordinates (vlax-make-safearray vlax-vbDouble '(0 . 3)))
  (vlax-safearray-fill coordinates (list (car start) (cadr start) (car end) (cadr end)))
  coordinates
)

(defun bplink:configure-line (object coordinates elevation layer)
  (vla-put-Normal object (vlax-3d-point '(0.0 0.0 1.0)))
  (vla-put-Elevation object elevation)
  (vla-put-Coordinates object coordinates)
  (vla-put-Layer object layer)
  (vla-put-Closed object :vlax-false)
  (vla-put-Thickness object 0.0)
  (vla-put-Color object 256)
  (vla-put-Linetype object "ByLayer")
  (vla-put-ConstantWidth object 50.0)
)

(defun bplink:rollback (document undo-open created / object outcome)
  (foreach object created
    (setq outcome (vl-catch-all-apply 'vla-delete (list object)))
    (if (vl-catch-all-error-p outcome)
      (progn
        (princ (strcat "\n清理本批线段失败: " (vl-catch-all-error-message outcome)))
        (setq outcome (vl-catch-all-apply 'vla-get-Handle (list object)))
        (if (not (vl-catch-all-error-p outcome)) (princ (strcat "，句柄 " outcome)))
      )
    )
  )
  (if undo-open
    (progn
      (setq outcome (vl-catch-all-apply 'vla-EndUndoMark (list document)))
      (if (vl-catch-all-error-p outcome)
        (princ (strcat "\n结束撤销组失败: " (vl-catch-all-error-message outcome)))
      )
    )
  )
)

(defun c:BPLINK (/ *error* doc space layer blocks plan segments segment coords object created undo-open)
  (defun *error* (message)
    (bplink:rollback doc undo-open created)
    (if message
      (if (wcmatch (strcase message) "*CANCEL*,*QUIT*,*BREAK*")
        (princ "\n已取消 BPLINK。")
        (princ (strcat "\nBPLINK: " message))
      )
    )
    (princ)
  )
  (vl-load-com)
  (setq layer (getvar "CLAYER"))
  (cond
    ((or (/= 1 (getvar "TILEMODE")) (/= 0 (getvar "BLOCKEDITOR")))
     (princ "\n请在模型标签页运行 BPLINK。"))
    ((not (bplink:output-layer-p layer))
     (princ "\n当前图层锁定或不可见，无法画线。"))
    ((not (bplink:undo-ready-p))
     (princ "\n请启用完整撤销并结束已有撤销组后再运行 BPLINK。"))
    (t
     (setq doc (vla-get-ActiveDocument (vlax-get-acad-object))
           space (vla-get-ModelSpace doc)
           blocks (bplink:pick-blocks))
     (if (< (length blocks) 2)
       (princ "\n至少需要两个图块，本次没有画线。")
       (progn
         (setq plan (bplink:plan blocks) segments (car plan))
         (cond
           ((null segments) nil)
           ((or (/= 1 (getvar "TILEMODE"))
                (/= layer (getvar "CLAYER"))
                (not (bplink:output-layer-p layer))
                (not (bplink:undo-ready-p)))
            (princ "\n工作空间、图层或撤销状态已改变，本次没有画线。")
            (setq plan (list nil (1- (length blocks))))
           )
           (t
            (vla-StartUndoMark doc)
            (setq undo-open T)
            (foreach segment segments
              (setq coords (bplink:coords segment)
                    object (vla-AddLightWeightPolyline space coords)
                    created (cons object created))
              (bplink:configure-line object coords (caddr (car segment)) layer)
            )
            (vla-EndUndoMark doc)
            (setq undo-open nil created nil)
           )
         )
         (princ (strcat "\nBPLINK 完成。选块 " (itoa (length blocks))
                        " 个，生成 " (itoa (length (car plan))) " 段，跳过 "
                        (itoa (cadr plan)) " 对。"))
       )
     )
    )
  )
  (princ)
)

(princ "\nBPLINK 已加载。输入 BPLINK，点选图块，或输入 F 框选，回车完成。")
(princ)
