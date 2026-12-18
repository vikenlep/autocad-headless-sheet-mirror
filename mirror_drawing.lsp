;; ============================================================================
;; AutoCAD Headless Multi-Sheet Mirror & Twin-Block Transformation Engine
;;
;; Compatible with AutoCAD Core Console (accoreconsole.exe) -- pure AutoLISP
;; + native commands with zero ActiveX COM dependencies.
;;
;; Core Capabilities:
;;   1. Prevents backward text and inverted attributes inside mirrored static/
;;      nested blocks by constructing MIR_* twin block definitions via temporary
;;      entity-chain anchor tracking (_get_or_make_mir_block).
;;   2. Applies exact 2D reflection matrices in-place without exploding blocks.
;;   3. Handles locked PaperSpace VIEWPORTs safely via _.-VPORTS _L _OFF ->
;;      MSPACE/CVPORT/ZOOM _C -> _.-VPORTS _L _ON.
;;   4. Filters extreme outlier hatch seed points during bounding-box estimation.
;;
;; Author: Kun Li <vikenlep64@gmail.com>
;; License: MIT
;; ============================================================================

(defun _str (x)
  (if x (vl-princ-to-string x) "")
)

(defun _sanitize_bname (bn / s i ch out)
  (setq s (_str bn) out "" i 1)
  (while (<= i (strlen s))
    (setq ch (substr s i 1))
    (if (wcmatch ch "[A-Za-z0-9_-]")
      (setq out (strcat out ch))
      (setq out (strcat out "_"))
    )
    (setq i (1+ i))
  )
  out
)

;; Check whether a block definition contains fixed TEXT/MTEXT or nested ATTRIBs
(defun _blk_has_fixed_txt_or_nested_att (bn depth / blk e ed et res)
  (if (or (> depth 4) (not (setq blk (tblsearch "BLOCK" bn))))
    nil
    (progn
      (setq e (cdr (assoc -2 blk)) res nil)
      (while (and e (not res))
        (setq ed (entget e) et (cdr (assoc 0 ed)))
        (cond
          ((or (= et "TEXT") (= et "MTEXT") (= et "MULTILEADER") (= et "ATTRIB"))
            (setq res T)
          )
          ((= et "INSERT")
            (if (_blk_has_fixed_txt_or_nested_att (cdr (assoc 2 ed)) (1+ depth))
              (setq res T)
            )
          )
        )
        (setq e (entnext e))
      )
      res
    )
  )
)

;; Compute robust bounding-box center (filters out-of-bounds hatch origin/seeds)
(defun _ent_center (e minx maxx miny maxy / ed et xs ys fxs fys p item xmin xmax ymin ymax)
  (setq ed (entget e) et (cdr (assoc 0 ed)))
  (setq xs nil ys nil fxs nil fys nil)
  (cond
    ((= et "HATCH")
      (foreach item ed
        (if (= (car item) 10)
          (progn
            (setq p (cdr item))
            (if (listp p)
              (progn
                (if (and (> (car p) minx) (< (car p) maxx)
                         (> (cadr p) miny) (< (cadr p) maxy))
                  (setq fxs (cons (car p) fxs) fys (cons (cadr p) fys))
                )
                (if (or (/= (car p) 0.0) (/= (cadr p) 0.0))
                  (setq xs (cons (car p) xs) ys (cons (cadr p) ys))
                )
              )
            )
          )
        )
      )
      (if (and fxs fys) (setq xs fxs ys fys))
    )
    ((or (= et "LWPOLYLINE") (= et "LEADER") (= et "SPLINE"))
      (foreach item ed
        (if (= (car item) 10)
          (progn
            (setq p (cdr item))
            (if (listp p) (setq xs (cons (car p) xs) ys (cons (cadr p) ys)))
          )
        )
      )
    )
    ((= et "DIMENSION")
      (foreach k '(10 11 13 14)
        (if (setq p (cdr (assoc k ed)))
          (if (listp p) (setq xs (cons (car p) xs) ys (cons (cadr p) ys)))
        )
      )
    )
    ((= et "LINE")
      (foreach k '(10 11)
        (if (setq p (cdr (assoc k ed)))
          (if (listp p) (setq xs (cons (car p) xs) ys (cons (cadr p) ys)))
        )
      )
    )
    (T
      (if (setq p (cdr (assoc 10 ed)))
        (if (listp p) (setq xs (cons (car p) xs) ys (cons (cadr p) ys)))
      )
    )
  )
  (if (and xs ys)
    (progn
      (setq xmin (apply 'min xs) xmax (apply 'max xs))
      (setq ymin (apply 'min ys) ymax (apply 'max ys))
      (list (* 0.5 (+ xmin xmax)) (* 0.5 (+ ymin ymax)))
    )
    nil
  )
)

;; Collect all top-level entities created after anchor pre_e (excluding ATTRIB/SEQEND)
(defun _collect_after (pre_e / ss e ed et)
  (setq ss (ssadd))
  (setq e (entnext pre_e))
  (while e
    (setq ed (entget e) et (cdr (assoc 0 ed)))
    (if (and (/= et "ATTRIB") (/= et "SEQEND"))
      (ssadd e ss)
    )
    (setq e (entnext e))
  )
  ss
)

;; Build mirrored twin block definition MIR_k_<bn> using temporary POINT anchor
(setq *MIR_BLK_CACHE* nil)
(setq *MIR_BLK_IDX* 0)

(defun _get_or_make_mir_block (bn skip_fn / cached newbn old_ctab s0 pre_e e1 ss_exp ss_mir ent_list i e_cur cur_ed cur_bn sx sy sub_mir ss_blk)
  (if (setq cached (assoc bn *MIR_BLK_CACHE*))
    (cdr cached)
    (progn
      (setq *MIR_BLK_IDX* (1+ *MIR_BLK_IDX*))
      (setq newbn (strcat "MIR_" (itoa *MIR_BLK_IDX*) "_" (_sanitize_bname bn)))
      (if (tblsearch "BLOCK" newbn)
        (progn
          (setq *MIR_BLK_CACHE* (cons (cons bn newbn) *MIR_BLK_CACHE*))
          newbn
        )
        (progn
          (setq old_ctab (getvar "CTAB"))
          (if (/= old_ctab "Model") (setvar "CTAB" "Model"))
          (setq s0 (list 5000000.0 5000000.0 0.0))
          (command "_.POINT" (list 4900000.0 4900000.0 0.0))
          (setq pre_e (entlast))

          (setvar "ATTREQ" 0)
          (command "_.-INSERT" bn s0 1.0 1.0 0.0)
          (setq e1 (entlast))
          (if (and e1 (not (equal e1 pre_e)))
            (progn
              (command "_.EXPLODE" e1)
              (setq ss_exp (_collect_after pre_e))
              (if (> (sslength ss_exp) 0)
                (progn
                  (setvar "MIRRTEXT" 0)
                  (setvar "MIRRHATCH" 1)
                  (command "_.MIRROR" ss_exp "" s0 (list 5000000.0 5000100.0 0.0) "_Y")
                  (setq ss_mir (_collect_after pre_e))
                  (if (> (sslength ss_mir) 0)
                    (progn
                      (setq i 0 ent_list nil)
                      (while (< i (sslength ss_mir))
                        (setq ent_list (cons (ssname ss_mir i) ent_list))
                        (setq i (1+ i))
                      )
                      ;; Recursively replace nested INSERTs carrying fixed text/attributes
                      (foreach e_cur ent_list
                        (if (entget e_cur)
                          (progn
                            (setq cur_ed (entget e_cur))
                            (if (= (cdr (assoc 0 cur_ed)) "INSERT")
                              (progn
                                (setq cur_bn (cdr (assoc 2 cur_ed)))
                                (if (and (or (not skip_fn) (not (apply skip_fn (list cur_bn))))
                                         (_blk_has_fixed_txt_or_nested_att cur_bn 0))
                                  (progn
                                    (setq sx (if (cdr (assoc 41 cur_ed)) (cdr (assoc 41 cur_ed)) 1.0))
                                    (setq sy (if (cdr (assoc 42 cur_ed)) (cdr (assoc 42 cur_ed)) 1.0))
                                    (if (< (* sx sy) 0.0)
                                      (progn
                                        (setq sub_mir (_get_or_make_mir_block cur_bn skip_fn))
                                        (if sub_mir
                                          (progn
                                            (setq cur_ed (subst (cons 2 sub_mir) (assoc 2 cur_ed) cur_ed))
                                            (setq cur_ed (subst (cons 41 (- sx)) (assoc 41 cur_ed) cur_ed))
                                            (entmod cur_ed)
                                            (entupd e_cur)
                                          )
                                        )
                                      )
                                    )
                                  )
                                )
                              )
                            )
                          )
                        )
                      )
                      (setq ss_blk (_collect_after pre_e))
                      (if (> (sslength ss_blk) 0)
                        (command "_.-BLOCK" newbn s0 ss_blk "")
                      )
                    )
                  )
                )
              )
            )
          )
          (if (entget pre_e) (entdel pre_e))
          (if (/= old_ctab "Model") (setvar "CTAB" old_ctab))
          (if (tblsearch "BLOCK" newbn)
            (progn
              (setq *MIR_BLK_CACHE* (cons (cons bn newbn) *MIR_BLK_CACHE*))
              newbn
            )
            nil
          )
        )
      )
    )
  )
)

;; Replace queued INSERTs in-place with MIR twin block + exact reflection transform
(defun _apply_mir_blocks_inplace (records x_axis skip_fn / rec e orig_bn p10 sx sy rot newbn ed p_new rot_new)
  (foreach rec records
    (setq e       (nth 0 rec))
    (setq orig_bn (nth 1 rec))
    (setq p10     (nth 2 rec))
    (setq sx      (nth 3 rec))
    (setq sy      (nth 4 rec))
    (setq rot     (nth 5 rec))
    (if (entget e)
      (progn
        (setq newbn (_get_or_make_mir_block orig_bn skip_fn))
        (if newbn
          (progn
            (setq p_new (list (- (* 2.0 x_axis) (car p10)) (cadr p10) (if (caddr p10) (caddr p10) 0.0)))
            (setq rot_new (- rot))
            (setq ed (entget e))
            (setq ed (subst (cons 2 newbn) (assoc 2 ed) ed))
            (setq ed (subst (cons 10 p_new) (assoc 10 ed) ed))
            (if (assoc 41 ed) (setq ed (subst (cons 41 sx) (assoc 41 ed) ed)) (setq ed (append ed (list (cons 41 sx)))))
            (if (assoc 42 ed) (setq ed (subst (cons 42 sy) (assoc 42 ed) ed)) (setq ed (append ed (list (cons 42 sy)))))
            (if (assoc 50 ed) (setq ed (subst (cons 50 rot_new) (assoc 50 ed) ed)) (setq ed (append ed (list (cons 50 rot_new)))))
            (entmod ed)
            (entupd e)
          )
        )
      )
    )
  )
)

;; Safely re-center a locked PaperSpace VIEWPORT around a mirrored ModelSpace axis
(defun _mirror_viewport_center (vp_ent x_axis / vp_ed vp_id p12 p17 ms_vh old_cx new_cx ms_cy)
  (if vp_ent
    (progn
      (setq vp_ed (entget vp_ent))
      (setq vp_id (cdr (assoc 69 vp_ed)))
      (setq p12   (cdr (assoc 12 vp_ed)))
      (setq p17   (cdr (assoc 17 vp_ed)))
      (setq ms_vh (cdr (assoc 45 vp_ed)))
      (setq old_cx (+ (car p17) (car p12)))
      (setq new_cx (- (* 2.0 x_axis) old_cx))
      (setq ms_cy  (+ (cadr p17) (cadr p12)))
      (command "_.-VPORTS" "_L" "_OFF" vp_ent "")
      (command "_.MSPACE")
      (setvar "CVPORT" vp_id)
      (command "_.ZOOM" "_C" (list new_cx ms_cy 0.0) ms_vh)
      (command "_.PSPACE")
      (command "_.-VPORTS" "_L" "_ON" vp_ent "")
    )
  )
)

;; Generic ModelSpace vertical-axis mirror command (prompts or runs headlessly around x=0.0)
(defun RUNMIRROR_AXIS (x_axis / old_cmdecho old_mirrtext old_mirrhatch old_osmode old_pickstyle old_attreq
                                layer_states lrec lname lflags lcol
                                ss_geom recs e ed et lay bn c sx sy rot)
  (setq old_cmdecho   (getvar "CMDECHO"))
  (setq old_mirrtext  (getvar "MIRRTEXT"))
  (setq old_mirrhatch (getvar "MIRRHATCH"))
  (setq old_osmode    (getvar "OSMODE"))
  (setq old_pickstyle (getvar "PICKSTYLE"))
  (setq old_attreq    (getvar "ATTREQ"))

  (setvar "CMDECHO" 0)
  (setvar "MIRRTEXT" 0)
  (setvar "MIRRHATCH" 1)
  (setvar "OSMODE" 0)
  (setvar "PICKSTYLE" 0)
  (setvar "ATTREQ" 0)
  (command "_.UCS" "_W")

  ;; Save and unlock/thaw/turn-on all layers before transformation
  (setq layer_states nil)
  (setq lrec (tblnext "LAYER" T))
  (while lrec
    (setq lname  (cdr (assoc 2 lrec)))
    (setq lflags (if (cdr (assoc 70 lrec)) (cdr (assoc 70 lrec)) 0))
    (setq lcol   (if (cdr (assoc 62 lrec)) (cdr (assoc 62 lrec)) 7))
    (setq layer_states (cons (list lname lflags lcol) layer_states))
    (setq lrec (tblnext "LAYER"))
  )
  (command "_.-LAYER" "_U" "*" "_T" "*" "_ON" "*" "")

  (setvar "CTAB" "Model")
  (setq ss_geom (ssadd) recs nil)
  (setq e (entnext))
  (while e
    (setq ed (entget e))
    (setq et (cdr (assoc 0 ed)))
    (setq lay (if (cdr (assoc 410 ed)) (cdr (assoc 410 ed)) "Model"))
    (if (and (= lay "Model") (/= et "ATTRIB") (/= et "SEQEND"))
      (if (and (= et "INSERT") (_blk_has_fixed_txt_or_nested_att (cdr (assoc 2 ed)) 0))
        (setq recs (cons (list e (cdr (assoc 2 ed)) (cdr (assoc 10 ed))
          (if (cdr (assoc 41 ed)) (cdr (assoc 41 ed)) 1.0)
          (if (cdr (assoc 42 ed)) (cdr (assoc 42 ed)) 1.0)
          (if (cdr (assoc 50 ed)) (cdr (assoc 50 ed)) 0.0)) recs))
        (ssadd e ss_geom)
      )
    )
    (setq e (entnext e))
  )

  (if (> (sslength ss_geom) 0)
    (command "_.MIRROR" ss_geom "" (list x_axis 0.0 0.0) (list x_axis 1000.0 0.0) "_Y")
  )
  (_apply_mir_blocks_inplace recs x_axis nil)

  ;; Restore original layer visibility/lock state
  (foreach st layer_states
    (setq lname (nth 0 st) lflags (nth 1 st) lcol (nth 2 st))
    (if (< lcol 0) (command "_.-LAYER" "_OFF" lname ""))
    (if (> (logand lflags 1) 0) (command "_.-LAYER" "_F" lname ""))
    (if (> (logand lflags 4) 0) (command "_.-LAYER" "_LO" lname ""))
  )

  (setvar "MIRRTEXT" old_mirrtext)
  (setvar "MIRRHATCH" old_mirrhatch)
  (setvar "OSMODE" old_osmode)
  (setvar "PICKSTYLE" old_pickstyle)
  (setvar "ATTREQ" old_attreq)
  (setvar "CMDECHO" old_cmdecho)

  (command "_.REGENALL")
  (command "_.AUDIT" "_Y")
  (princ "\nMIRROR_ALL_DONE\n")
  (princ)
)

(defun c:RUNMIRROR ( / ax)
  (setq ax (getreal "\nEnter vertical mirror axis X <0.0>: "))
  (if (not ax) (setq ax 0.0))
  (RUNMIRROR_AXIS ax)
)
