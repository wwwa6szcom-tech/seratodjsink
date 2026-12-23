"""Standalone macOS desktop GUI. No integration writes and no track automation."""
from __future__ import annotations
import os, queue, threading, subprocess, sys, time, tkinter as tk
from collections import Counter
from pathlib import Path
from tkinter import ttk, filedialog, messagebox
from dataclasses import replace
from .core import Store, GENRES, UNKNOWN, discover, recommend, path_key, camelot, positive_bpm, same_audio_model
from .audio import analyze, analyze_ai, LocalGenreModel, executable, bundled_model
from .serato import default_db, import_library, HistoryMonitor

BG="#111114"; PANEL="#1c1c20"; FG="#f2eff1"; MUTED="#b2a9af"; ACCENT="#f1606b"; LINE="#383039"
def bpm(t): return f"{t.bpm:.1f}" if t.bpm else "—"
def tags(t): return " / ".join(t.genre_tags or [t.genre])
def short(s,n=45): return s if len(s)<=n else s[:n-1]+"…"

class App:
    def __init__(self,root):
        self.root=root; self.prep_only=os.getenv("SHADY_FLOW_PREP_ONLY")=="1"; self.store=Store(); self.tracks={}; self.selected=None; self.current=None
        self.played=set(); self.model_folder=None; self.q=queue.Queue(); self.cancel=threading.Event()
        self.busy=False; self.watch=False; self.watch_id=0; self.scan_id=0; self.popup=None
        self.popup_compact=True
        self.last_scan_save=0.; self.last_scan_refresh=0.
        self.db=default_db(); self.lang="en" if os.getenv("SHADY_FLOW_LANG")=="en" else "zh"; self.rows={}; self.matches=[]; self.recrows={}
        self.filter=tk.StringVar(); self.genre=tk.StringVar(value="All")
        self.mode=tk.StringVar(value="Smooth" if self.lang=="en" else "平稳"); self.tolerance=tk.StringVar(value="8")
        self.double=tk.BooleanVar(value=True); self.float_on=tk.BooleanVar(value=False); self.hide_played=tk.BooleanVar(value=True)
        self.ai_rank=tk.BooleanVar(value=True)
        self.status=tk.StringVar(value="就绪 / Ready")
        self.current_label=tk.StringVar(value="—"); self.monitor_label=tk.StringVar(value="OFF")
        self.stats=tk.StringVar(value=""); self.progress=tk.DoubleVar(value=0)
        self.root.title(self.tr("DJ NB · 曲库准备","DJ NB · Library preparation") if self.prep_only else self.tr("DJ NB · FLOW","DJ NB · FLOW")); self.root.geometry("1260x760"); self.root.minsize(930,600)
        self.root.configure(bg=BG)
        try: self.tracks=self.store.load()
        except Exception as e: messagebox.showwarning("DJ NB · FLOW",f"无法读取缓存，不会覆盖原文件。\n{e}"); self.store=None
        self.build(); self.refresh()
        self.filter.trace_add("write",lambda *_: self.schedule_refresh())
        self.genre.trace_add("write",lambda *_: self.schedule_refresh())
        self.root.protocol("WM_DELETE_WINDOW",self.close)
        self.root.after(100,self.drain)
    def tr(self,zh,en): return zh if self.lang=="zh" else en
    def set_status(self,zh,en=None): self.status.set(self.tr(zh,en or zh))
    def build(self):
        self.root.title(self.tr("DJ NB · 曲库准备","DJ NB · Library preparation") if self.prep_only else self.tr("DJ NB · FLOW","DJ NB · FLOW"))
        for w in self.root.winfo_children(): w.destroy()
        s=ttk.Style(self.root)
        s.theme_use("clam")
        s.configure(".",background=BG,foreground=FG,font=("Helvetica",12))
        s.configure("TFrame",background=BG)
        s.configure("TLabel",background=BG,foreground=FG)
        s.configure("Muted.TLabel",foreground=MUTED)
        s.configure("Title.TLabel",font=("Helvetica",24,"bold"),foreground=ACCENT)
        s.configure("Section.TLabel",font=("Helvetica",15,"bold"))
        s.configure("TButton",background=PANEL,foreground=FG,bordercolor=LINE,lightcolor=LINE,darkcolor=LINE,padding=(12,8),font=("Helvetica",11,"bold"))
        s.map("TButton",background=[("active",LINE),("disabled","#212024")],foreground=[("disabled",MUTED)])
        s.configure("Accent.TButton",background=ACCENT,foreground=BG)
        s.map("Accent.TButton",background=[("active","#ff9098")],foreground=[("disabled",MUTED)])
        s.configure("TEntry",fieldbackground=PANEL,foreground=FG,insertcolor=FG,bordercolor=LINE,padding=8)
        s.configure("TCombobox",fieldbackground=PANEL,foreground=FG,background=PANEL,arrowcolor=FG,padding=6)
        s.map("TCombobox",fieldbackground=[("readonly",PANEL)],foreground=[("readonly",FG)])
        s.configure("Treeview",background=PANEL,fieldbackground=PANEL,foreground=FG,rowheight=32,borderwidth=0)
        s.configure("Treeview.Heading",background=LINE,foreground=FG,padding=7,font=("Helvetica",11,"bold"))
        s.map("Treeview",background=[("selected","#752e3a")],foreground=[("selected",FG)])
        s.configure("TCheckbutton",background=BG,foreground=FG)
        s.configure("Horizontal.TProgressbar",troughcolor=PANEL,background=ACCENT,bordercolor=PANEL)
        top=ttk.Frame(self.root,padding=(18,16)); top.pack(fill="x")
        ttk.Label(top,text=self.tr("DJ NB · 曲库准备","DJ NB · Library preparation") if self.prep_only else "DJ NB · FLOW",style="Title.TLabel").pack(side="left")
        ttk.Label(top,text="by：ACKARY",style="Muted.TLabel").pack(side="left",padx=12)
        ttk.Label(top,text=self.tr("  •  仅演出前分析，不修改 Serato","  •  Prepare before performing; no Serato writes") if self.prep_only else self.tr("  •  本地工具","  •  LOCAL DJ COMPANION"),style="Muted.TLabel").pack(side="left",padx=8)
        ttk.Button(top,text="EN" if self.lang=="zh" else "中文",command=self.toggle_language).pack(side="right")
        tools=ttk.Frame(self.root,padding=(18,0,18,10)); tools.pack(fill="x")
        self.scan_buttons=[]
        for zh,en,fn,accent in [
            ("扫描音乐文件夹","Scan folder",self.scan_folder,True),("导入 Serato","Import Serato",self.scan_serato,False),
            ("AI 模型","AI model",self.choose_model,False),("AI 深度分析","Analyze AI audio",self.deep_ai,True),
            ("重分析待确认","Reanalyze unknown",self.reanalyze,False)]:
            b=ttk.Button(tools,text=self.tr(zh,en),command=fn,style="Accent.TButton" if accent else "TButton");b.pack(side="left",padx=(0,7));self.scan_buttons.append(b)
        ttk.Button(tools,text=self.tr("停止扫描","Stop"),command=self.cancel.set).pack(side="left")
        ttk.Label(tools,textvariable=self.stats,style="Muted.TLabel").pack(side="right")
        body=ttk.Panedwindow(self.root,orient="horizontal");body.pack(expand=True,fill="both",padx=18)
        left=ttk.Frame(body,padding=(0,0,8,0)); right=ttk.Frame(body,padding=(12,0,0,0))
        body.add(left,weight=3);body.add(right,weight=2)
        ttk.Label(left,text=self.tr("曲库","LIBRARY"),style="Section.TLabel").pack(anchor="w")
        filt=ttk.Frame(left);filt.pack(fill="x",pady=8)
        ttk.Label(filt,text=self.tr("搜索","Search")).pack(side="left",padx=(0,5))
        ttk.Entry(filt,textvariable=self.filter,width=16).pack(side="left",fill="x",expand=True)
        self.genres=ttk.Combobox(filt,state="readonly",textvariable=self.genre,values=["All"]+GENRES,width=15);self.genres.pack(side="left",padx=(8,0))
        self.library=self.tree(left,[
            ("title",self.tr("歌名","Track"),170),("artist",self.tr("艺人","Artist"),120),("bpm","BPM",60),("key",self.tr("调性","Key"),54),
            ("genre",self.tr("曲风","Genre"),110),("source",self.tr("来源","Source"),70)])
        self.library.bind("<<TreeviewSelect>>",self.select_track)
        if not self.prep_only:self.library.bind("<Double-1>",lambda _:self.use_selected())
        actions=ttk.Frame(left);actions.pack(fill="x",pady=8)
        if not self.prep_only:ttk.Button(actions,text=self.tr("设为当前播放","Set current"),command=self.use_selected,style="Accent.TButton").pack(side="left")
        ttk.Button(actions,text=self.tr("编辑标签","Edit tags"),command=self.edit).pack(side="left",padx=6)
        ttk.Button(actions,text=self.tr("在访达显示","Reveal"),command=self.reveal).pack(side="left")
        self.detail=ttk.Label(left,text="",style="Muted.TLabel",wraplength=560,justify="left");self.detail.pack(anchor="w",fill="x")
        ttk.Label(right,text=self.tr("演出推荐","NEXT TRACK"),style="Section.TLabel").pack(anchor="w")
        now=ttk.Frame(right,padding=(0,8));now.pack(fill="x")
        ttk.Label(now,text=self.tr("当前参考曲目","CURRENT REFERENCE"),style="Muted.TLabel").pack(anchor="w")
        ttk.Label(now,textvariable=self.current_label,font=("Helvetica",16,"bold"),wraplength=460).pack(anchor="w",pady=(4,8))
        controls=ttk.Frame(right);controls.pack(fill="x")
        ttk.Label(controls,text=self.tr("策略","Mode")).pack(side="left")
        modes=["平稳","升速","跨风格"] if self.lang=="zh" else ["Smooth","Build","Crossover"]
        self.mode_combo=ttk.Combobox(controls,textvariable=self.mode,values=modes,state="readonly",width=9);self.mode_combo.pack(side="left",padx=5)
        ttk.Label(controls,text="± BPM").pack(side="left",padx=(7,2))
        tol=ttk.Combobox(controls,textvariable=self.tolerance,values=["3","5","8","12","20"],state="readonly",width=4);tol.pack(side="left")
        for w in (self.mode_combo,tol): w.bind("<<ComboboxSelected>>",lambda _:self.refresh_rec())
        opts=ttk.Frame(right);opts.pack(fill="x",pady=6)
        ttk.Checkbutton(opts,text=self.tr("半拍／双拍","Half/double"),variable=self.double,command=self.refresh_rec).pack(side="left")
        ttk.Checkbutton(opts,text=self.tr("排除已播","Skip played"),variable=self.hide_played,command=self.refresh_rec).pack(side="left",padx=8)
        ttk.Checkbutton(opts,text=self.tr("AI 音频匹配","AI audio matching"),variable=self.ai_rank,command=self.refresh_rec).pack(side="left")
        self.reclist=self.tree(right,[("match",self.tr("匹配","Fit"),53),("method","AI",45),("title",self.tr("下一首","Next track"),145),("bpm","BPM",60),("key","Key",45),("genre",self.tr("曲风","Genre"),92)])
        self.reclist.bind("<<TreeviewSelect>>",self.rec_detail_select);self.reclist.bind("<Double-1>",lambda _:self.copy_selected(False))
        self.rec_detail=ttk.Label(right,text="",style="Muted.TLabel",wraplength=460);self.rec_detail.pack(anchor="w",pady=(5,2))
        bottom=ttk.Frame(right);bottom.pack(fill="x",pady=7)
        ttk.Button(bottom,text=self.tr("确认已切歌","Confirm transition"),command=self.use_rec).pack(side="left")
        ttk.Button(bottom,text=self.tr("清空已播","Reset played"),command=self.clear_played).pack(side="left",padx=6)
        copies=ttk.Frame(right);copies.pack(fill="x",pady=(0,7))
        ttk.Button(copies,text=self.tr("复制歌名","Copy title"),command=lambda:self.copy_selected(False)).pack(side="left")
        ttk.Button(copies,text=self.tr("复制艺人 + 歌名","Copy artist + title"),command=lambda:self.copy_selected(True)).pack(side="left",padx=6)
        ttk.Checkbutton(bottom,text=self.tr("置顶浮窗","Overlay"),variable=self.float_on,command=self.toggle_popup).pack(side="right")
        live=ttk.Frame(right);live.pack(fill="x")
        self.watch_b=ttk.Button(live,text=self.tr("监听 Serato 历史","Watch history"),command=self.toggle_watch);self.watch_b.pack(side="left")
        ttk.Label(live,textvariable=self.monitor_label,style="Muted.TLabel",wraplength=250).pack(side="left",padx=8)
        ttk.Label(right,text=self.tr("历史监听为实验功能，可能延迟；不等同于当前推子或播放中的歌曲。","History watch is experimental and may lag; it is not live deck/mixer state."),style="Muted.TLabel",wraplength=460).pack(anchor="w",pady=6)
        if self.prep_only:
            # Retain internal widgets for shared refresh methods, but do not
            # expose legacy history/track-selection/performance controls.
            body.forget(right)
        foot=ttk.Frame(self.root,padding=(18,5,18,14));foot.pack(fill="x")
        ttk.Label(foot,textvariable=self.status,style="Muted.TLabel",wraplength=900).pack(side="left")
        ttk.Progressbar(foot,variable=self.progress,maximum=100,length=150).pack(side="right")
        self.update_busy()
    def tree(self,parent,cols):
        frame=ttk.Frame(parent);frame.pack(fill="both",expand=True)
        tree=ttk.Treeview(frame,columns=[x[0] for x in cols],show="headings",selectmode="browse")
        sb=ttk.Scrollbar(frame,orient="vertical",command=tree.yview);tree.configure(yscrollcommand=sb.set)
        tree.pack(side="left",fill="both",expand=True);sb.pack(side="right",fill="y")
        for col,label,width in cols:
            tree.heading(col,text=label,command=lambda c=col:self.sort(tree,c))
            tree.column(col,width=width,minwidth=38,stretch=col in ("title","artist","genre"),anchor="center" if col in ("match","bpm","key") else "w")
        return tree
    def sort(self,tree,col):
        reverse=getattr(tree,"_sort",(None,False))[0]==col and not getattr(tree,"_sort",(None,False))[1]
        def key(i):
            val=tree.set(i,col)
            try: return (0,float(val))
            except ValueError:return (1,val.casefold())
        for i,k in enumerate(sorted(tree.get_children(),key=key,reverse=reverse)):tree.move(k,"",i)
        tree._sort=(col,reverse)
    def toggle_language(self):
        pairs={"平稳":"Smooth","升速":"Build","跨风格":"Crossover","Smooth":"平稳","Build":"升速","Crossover":"跨风格"}
        self.mode.set(pairs.get(self.mode.get(),"平稳"));self.lang="en" if self.lang=="zh" else "zh"
        self.build();self.refresh();self.refresh_rec()
    def update_busy(self):
        for b in self.scan_buttons: b.configure(state="disabled" if self.busy or self.watch or self.float_on.get() else "normal")
    def save(self):
        if not self.store: return
        try:self.store.save(self.tracks)
        except Exception as e:self.set_status(f"缓存保存失败：{e}")
    def schedule_refresh(self):
        if getattr(self,"refresh_job",None): self.root.after_cancel(self.refresh_job)
        self.refresh_job=self.root.after(150,self.refresh)
    def refresh(self):
        self.refresh_job=None
        self.library.delete(*self.library.get_children());self.rows={}
        term=self.filter.get().strip().casefold(); g=self.genre.get(); selected_iid=None
        for t in sorted(self.tracks.values(),key=lambda t:(t.title.casefold(),t.artist.casefold())):
            if g!="All" and g not in (t.genre_tags or [t.genre]):continue
            if term and term not in " ".join([t.title,t.artist,t.path,t.genre,t.key]).casefold():continue
            iid=self.library.insert("","end",values=(t.title,t.artist,bpm(t),t.key or "—",tags(t),t.source));self.rows[iid]=t.path
            if t.path==self.selected:selected_iid=iid
        if selected_iid:self.library.selection_set(selected_iid)
        num=sum(t.genre!=UNKNOWN for t in self.tracks.values())
        analyzed=sum(bool(t.audio_embedding and t.embedding_model) for t in self.tracks.values())
        self.stats.set(self.tr(f"{len(self.tracks)} 首 · {num} 已分类 · AI {analyzed}",f"{len(self.tracks)} tracks · {num} classified · AI {analyzed}"))
        self.refresh_rec()
    def select_track(self,_=None):
        sel=self.library.selection()
        if not sel:return
        self.selected=self.rows.get(sel[0]); t=self.tracks.get(self.selected)
        if t:self.detail.configure(text=f"{t.path}\nBPM: {t.bpm_source or '—'}   Key: {t.key_source or '—'}   Genre: {t.genre_source}\nAI: {'✓' if t.audio_embedding else '—'} {t.ai_error}\n{t.error}")
    def activate(self,p,source):
        if p not in self.tracks:return
        if self.current and self.current!=p:self.played.add(self.current)
        self.current=p; t=self.tracks[p]
        self.current_label.set(f"{short(t.label,48)}\n{bpm(t)} BPM  ·  {t.key or '—'}  ·  {tags(t)}")
        self.set_status(f"参考曲目：{source}",f"Reference: {source}")
        self.refresh_rec()
    def use_selected(self):
        self.select_track()
        if self.selected:self.activate(self.selected,self.tr("手动选择","manual selection"))
    def refresh_rec(self):
        self.reclist.delete(*self.reclist.get_children());self.recrows={}
        self.rec_detail.configure(text="")
        if not self.current or self.current not in self.tracks:self.matches=[];self.draw_popup();return
        mode={"Smooth":"平稳","Build":"升速","Crossover":"跨风格"}.get(self.mode.get(),self.mode.get())
        self.matches=recommend(self.tracks[self.current],self.tracks.values(),limit=24,mode=mode,tolerance=float(self.tolerance.get()),allow_double=self.double.get(),played=self.played if self.hide_played.get() else (),use_ai=self.ai_rank.get())
        for m in self.matches:
            row=self.reclist.insert("","end",values=(m.score,"AI" if m.ai_similarity is not None else self.tr("规则","Rules"),m.track.label,bpm(m.track),m.track.key or "—",tags(m.track)));self.recrows[row]=m
        self.draw_popup()
    def rec_detail_select(self,_=None):
        sel=self.reclist.selection()
        if sel and sel[0] in self.recrows:self.rec_detail.configure(text=self.recrows[sel[0]].reason)
    def use_rec(self):
        sel=self.reclist.selection()
        if sel and sel[0] in self.recrows:self.activate(self.recrows[sel[0]].track.path,self.tr("手动确认切歌","confirmed transition"))
    def copy_selected(self,full=False):
        sel=self.reclist.selection()
        if sel and sel[0] in self.recrows:self.copy_track(self.recrows[sel[0]].track,full)
    def copy_track(self,t,full=False):
        value=f"{t.artist} - {t.title}" if full and t.artist else t.title
        try:
            if sys.platform=="darwin":subprocess.run(["/usr/bin/pbcopy"],input=value.encode("utf-8"),check=True,timeout=3)
            else:self.root.clipboard_clear();self.root.clipboard_append(value);self.root.update_idletasks()
            self.copy_feedback=self.tr("已复制：","Copied: ")+value
            self.set_status(self.copy_feedback);
            if self.popup and hasattr(self,"popup_feedback"):self.popup_feedback.configure(text=short(self.copy_feedback,55))
        except Exception as e:self.set_status(f"Clipboard error: {e}")
    def clear_played(self):self.played.clear();self.refresh_rec()
    def edit(self):
        self.select_track();t=self.tracks.get(self.selected)
        if not t:return
        if self.busy:return
        win=tk.Toplevel(self.root);win.title(self.tr("编辑本地缓存标签","Edit cached tags"));win.configure(bg=BG);win.transient(self.root)
        frm=ttk.Frame(win,padding=20);frm.pack(fill="both",expand=True)
        vals=[tk.StringVar(value=t.title),tk.StringVar(value=t.artist),tk.StringVar(value=str(t.bpm or "")),tk.StringVar(value=t.key),tk.StringVar(value=t.genre)]
        for i,(label,v) in enumerate(zip([self.tr("歌名","Track"),self.tr("艺人","Artist"),"BPM","Camelot",self.tr("主曲风","Genre")],vals)):
            ttk.Label(frm,text=label).grid(row=i,column=0,sticky="w",pady=4,padx=5)
            w=ttk.Combobox(frm,textvariable=v,values=GENRES,state="readonly",width=24) if i==4 else ttk.Entry(frm,textvariable=v,width=27)
            w.grid(row=i,column=1,sticky="ew",pady=4)
        def save_edit():
            b=positive_bpm(vals[2].get());k=camelot(vals[3].get())
            if vals[2].get() and not b or vals[3].get() and not k:
                messagebox.showerror("DJ NB · FLOW",self.tr("BPM 或调性无效","Invalid BPM or Camelot key"),parent=win);return
            t.title,t.artist,t.bpm,t.key,t.genre=vals[0].get(),vals[1].get(),b,k,vals[4].get()
            t.bpm_source=t.key_source=t.genre_source="手动 / Manual";t.manual_genre=True;t.genre_tags=[t.genre]
            self.save();self.refresh()
            if self.current==t.path:self.activate(t.path,"edited")
            win.destroy()
        ttk.Button(frm,text=self.tr("仅保存至本地缓存","Save to local cache only"),command=save_edit,style="Accent.TButton").grid(row=5,columnspan=2,pady=10)
    def reveal(self):
        t=self.tracks.get(self.selected)
        if t and sys.platform=="darwin": subprocess.Popen(["open","-R",t.path])
    def choose_model(self):
        model=bundled_model()
        if model:
            if messagebox.askyesno("DJ NB · FLOW",self.tr(
                "启用离线音频 AI 模型？即使曲风已知也会提取音频特征。建议演出前分批分析；选否则关闭新分析及 AI 匹配。",
                "Enable offline audio AI? It extracts audio features even from tagged tracks. Analyze in batches before performing. No disables new analysis and AI matching.")):
                self.model_folder=model;self.ai_rank.set(True)
                self.set_status("内置 AI 已启用，请点击 AI 深度分析或扫描曲库。","Bundled AI enabled; use Analyze AI audio or scan library.")
            else:
                self.model_folder=None;self.ai_rank.set(False);self.refresh_rec()
                self.set_status("AI 已关闭。","AI disabled.")
            return
        if getattr(sys,"frozen",False):
            messagebox.showinfo("DJ NB · FLOW",self.tr("此基础安装包使用文件标签分类。离线 AI 模型需完整 AI 安装包。","This basic installer classifies by metadata. The full AI installer includes the offline model."))
            return
        p=filedialog.askdirectory(title=self.tr("选择已下载的本地 AST 模型文件夹","Choose local AST model folder"))
        if p:self.model_folder=p;self.ai_rank.set(True);self.set_status("AI 模型已选择；下一次扫描时加载。","Local model selected; loaded on next scan.")
    def deep_ai(self):
        if not self.tracks:
            messagebox.showinfo("DJ NB · FLOW",self.tr("请先导入或扫描曲库。","Import or scan a library first."));return
        folder=self.model_folder or bundled_model()
        if not folder:
            messagebox.showinfo("DJ NB · FLOW",self.tr("请先选择本地模型或使用完整 AI 版。","Choose a local model or use the full AI edition."));return
        if not messagebox.askyesno("DJ NB · FLOW",self.tr(
            "分析未索引的本地音频（包括已分类曲目）；大曲库可能耗时数小时，建议演出前分批操作。停止后保留已完成分析，下次继续。开始？",
            "Analyze unindexed local audio, including tagged tracks? A large library may take hours. Stop and resume any time; use before performing.")): return
        self.model_folder=folder;self.ai_rank.set(True)
        paths={p:{} for p in self.tracks}
        self.start_scan(lambda:(paths,0),"本地",ai_only=True)
    def scan_folder(self):
        p=filedialog.askdirectory(initialdir=str(Path.home()/"Music"))
        if p:self.start_scan(lambda:({x:{} for x in discover(p)},0),"本地")
    def scan_serato(self):
        if self.db.is_file():self.start_scan(lambda:import_library(self.db),"Serato");return
        p=filedialog.askopenfilename(title="Serato master.sqlite",filetypes=[("SQLite","*.sqlite"),("All files","*")])
        if p:
            self.db=Path(p);self.start_scan(lambda:import_library(self.db),"Serato");return
        if messagebox.askyesno("DJ NB · FLOW",self.tr("选择旧版 _Serato_ 文件夹？","Select a legacy _Serato_ folder?")):
            f=filedialog.askdirectory(initialdir=str(Path.home()/"Music"))
            if f:self.start_scan(lambda:import_library(f),"Serato")
    def reanalyze(self):
        paths={p:{} for p,t in self.tracks.items() if not t.bpm or not t.key or t.genre==UNKNOWN or t.error}
        self.start_scan(lambda:(paths,0),"本地",force=True)
    def start_scan(self,loader,source,force=False,ai_only=False):
        if self.busy or self.watch or self.float_on.get():return
        try:executable("ffmpeg");executable("ffprobe")
        except Exception as e:messagebox.showerror("DJ NB · FLOW",str(e));return
        self.busy=True;self.update_busy();self.cancel.clear();self.progress.set(0)
        self.last_scan_save=self.last_scan_refresh=time.monotonic()
        self.scan_id+=1;job=self.scan_id;old=dict(self.tracks);folder=self.model_folder
        def worker():
            count=0;missing=0;errors=0
            try:
                rows,missing=loader()
                self.q.put(("status",f"分析 {len(rows)} 首 / Scanning {len(rows)} tracks"))
                model=None
                if folder and not self.cancel.is_set():
                    try:model=LocalGenreModel(folder)
                    except Exception as e:
                        if ai_only: raise RuntimeError(f"AI 模型未加载 / AI unavailable: {e}") from e
                        self.q.put(("status",f"AI 模型未加载，继续标签分析 / AI unavailable: {e}"))
                if ai_only and model is None: raise RuntimeError("AI model unavailable")
                for i,(p,hints) in enumerate(rows.items()):
                    if self.cancel.is_set():break
                    prev=old.get(p)
                    try:
                        st=Path(p).stat()
                        origin="Serato" if source=="Serato" or prev and prev.source=="Serato" else "本地"
                        unchanged=bool(prev and prev.mtime==st.st_mtime_ns and prev.size==st.st_size)
                        # Resumable AI pass; preserve tags (especially manual edits),
                        # and only re-read audio if its fingerprint/model changed.
                        if unchanged and not force and (ai_only or not prev.error):
                            t=replace(prev,source=origin)
                            if model and not self.cancel.is_set() and (not same_audio_model(t,model.identity) or t.ai_error):
                                t=analyze_ai(t,model)
                            elif ai_only:
                                self.q.put(("progress",job,100*(i+1)/max(len(rows),1)))
                                continue
                        else:
                            t=analyze(p,source=origin,hints=hints,previous=prev,model=model)
                        self.q.put(("track",job,t));count+=1;errors+=bool(t.error or t.ai_error)
                    except Exception:errors+=1
                    self.q.put(("progress",job,100*(i+1)/max(len(rows),1)))
                self.q.put(("done",job,count,missing,errors,self.cancel.is_set()))
            except Exception as e:self.q.put(("scan_error",job,str(e)))
        threading.Thread(target=worker,daemon=True).start()
    def toggle_watch(self):
        if self.watch:
            self.watch=False;self.watch_id+=1;self.monitor_label.set("OFF");self.watch_b.configure(text=self.tr("监听 Serato 历史","Watch history"));self.update_busy();return
        if self.busy:messagebox.showinfo("DJ NB · FLOW",self.tr("请先停止扫描","Stop scanning first"));return
        if not self.db.is_file():
            p=filedialog.askopenfilename(title="Serato master.sqlite",filetypes=[("SQLite","*.sqlite")])
            if not p:return
            self.db=Path(p)
        self.watch=True;self.watch_id+=1;i=self.watch_id;self.update_busy();self.monitor_label.set("CONNECTING")
        self.watch_b.configure(text=self.tr("停止监听","Stop watch"))
        def worker():
            monitor=HistoryMonitor(self.db)
            import time
            while self.watch and self.watch_id==i:
                try:
                    event=monitor.poll();self.q.put(("watch_status",i,"HISTORY • ON"))
                    if event:self.q.put(("event",i,event))
                except Exception as e:self.q.put(("watch_status",i,f"ERROR · {e}"))
                time.sleep(2.5)
        threading.Thread(target=worker,daemon=True).start()
    def process_event(self,e):
        p=e.get("path")
        if p not in self.tracks:
            title=e.get("title","").strip().casefold();artist=e.get("artist","").strip().casefold()
            found=[t.path for t in self.tracks.values() if title and t.title.casefold()==title and (not artist or t.artist.casefold()==artist)]
            p=found[0] if len(found)==1 else None
        if p in self.tracks:self.activate(p,self.tr("Serato 最新历史记录（非实时）","latest Serato history (not real-time)"))
        else:self.set_status("历史曲目未匹配，请先导入曲库或手动选择。","History track not matched; import or select manually.")
    def toggle_popup(self):
        if self.float_on.get() and self.busy:
            self.float_on.set(False);messagebox.showinfo("DJ NB · FLOW",self.tr("先停止扫描，再启动浮窗。","Stop scan before opening overlay."));return
        if self.float_on.get() and not self.popup:
            self.popup=tk.Toplevel(self.root);self.popup.title("DJ NB · FLOW · NEXT");self.popup.configure(bg=PANEL);self.popup_compact=True;self.popup.geometry("380x172+40+95")
            self.popup.attributes("-topmost",True);self.popup.protocol("WM_DELETE_WINDOW",self.close_popup)
        elif not self.float_on.get() and self.popup:self.popup.destroy();self.popup=None
        self.update_busy();self.draw_popup()
    def close_popup(self):self.float_on.set(False);self.toggle_popup()
    def resize_popup(self):
        if not self.popup:return
        self.popup_compact=not self.popup_compact
        self.popup.geometry("380x172" if self.popup_compact else "510x440")
        self.draw_popup()
    def draw_popup(self):
        if not self.popup:return
        for w in self.popup.winfo_children():w.destroy()
        p=self.popup
        header=tk.Frame(p,bg=PANEL);header.pack(fill="x",padx=15,pady=(10,3))
        tk.Label(header,text="DJ NB  /  NEXT",bg=PANEL,fg=ACCENT,font=("Helvetica",14,"bold")).pack(side="left")
        tk.Button(header,text=self.tr("展开","Expand") if self.popup_compact else self.tr("收起","Collapse"),
                  command=self.resize_popup,takefocus=False).pack(side="right")
        curr=self.tracks.get(self.current)
        tk.Label(p,text=self.tr("参考：","REF: ")+(short(curr.label,47) if curr else self.tr("请选择歌曲","Select a track")),bg=PANEL,fg=MUTED,font=("Helvetica",11),wraplength=395,justify="left").pack(anchor="w",padx=15)
        if not self.matches:
            tk.Label(p,text=self.tr("暂无候选歌曲","No matching tracks"),bg=PANEL,fg=FG).pack(pady=25)
        for m in self.matches[:1 if self.popup_compact else 4]:
            row=tk.Frame(p,bg=BG,padx=10,pady=7);row.pack(fill="x",padx=13,pady=3)
            tk.Label(row,text=str(m.score),bg=BG,fg=ACCENT,font=("Helvetica",17,"bold"),width=3).pack(side="left")
            text=tk.Frame(row,bg=BG);text.pack(side="left",fill="x",expand=True)
            tk.Label(text,text=short(m.track.label,26 if self.popup_compact else 39),bg=BG,fg=FG,font=("Helvetica",12,"bold"),anchor="w").pack(fill="x")
            method="AI" if m.ai_similarity is not None else self.tr("规则","Rules")
            tk.Label(text,text=f"{bpm(m.track)} BPM · {m.track.key or '—'} · {method}",bg=BG,fg=MUTED,font=("Helvetica",11),anchor="w").pack(fill="x")
            if not self.popup_compact:
                tk.Button(row,text=self.tr("歌名","Title"),command=lambda t=m.track:self.copy_track(t,False),takefocus=False).pack(side="left")
            tk.Button(row,text=self.tr("复制","Copy") if self.popup_compact else self.tr("艺人+歌名","Artist+title"),command=lambda t=m.track:self.copy_track(t,True),takefocus=False).pack(side="left")
        self.popup_feedback=tk.Label(p,text="",bg=PANEL,fg=ACCENT,font=("Helvetica",11),wraplength=475);self.popup_feedback.pack(anchor="w",padx=15,pady=5)
    def drain(self):
        changed=False
        for _ in range(400):
            try:msg=self.q.get_nowait()
            except queue.Empty:break
            kind=msg[0]
            if kind=="track" and msg[1]==self.scan_id:self.tracks[msg[2].path]=msg[2];changed=True
            elif kind=="progress" and msg[1]==self.scan_id:self.progress.set(msg[2])
            elif kind=="status":self.status.set(msg[1])
            elif kind=="done" and msg[1]==self.scan_id:
                self.busy=False;self.update_busy();self.save();changed=True
                self.set_status(f"{'已停止' if msg[5] else '扫描完成'}：{msg[2]} 首 · 未定位 {msg[3]} · 异常 {msg[4]}",f"{'Stopped' if msg[5] else 'Done'}: {msg[2]} tracks · missing {msg[3]} · errors {msg[4]}")
            elif kind=="scan_error" and msg[1]==self.scan_id:
                self.busy=False;self.update_busy();self.save();self.status.set(msg[2]);messagebox.showerror("DJ NB · FLOW",msg[2])
            elif kind=="watch_status" and msg[1]==self.watch_id:self.monitor_label.set(short(msg[2],75))
            elif kind=="event" and msg[1]==self.watch_id:self.process_event(msg[2])
        if changed:
            now=time.monotonic()
            if not self.busy or now-self.last_scan_refresh>=5.:
                self.last_scan_refresh=now;self.schedule_refresh()
            if self.busy and now-self.last_scan_save>=60.:
                self.last_scan_save=now;self.save()
        self.root.after(120,self.drain)
    def close(self):
        if self.busy and not messagebox.askyesno("DJ NB · FLOW",self.tr("停止分析并退出？","Stop analysis and quit?")):return
        self.cancel.set();self.watch=False;self.watch_id+=1;self.save();self.root.destroy()

def main():
    root=tk.Tk(); App(root);root.mainloop()
