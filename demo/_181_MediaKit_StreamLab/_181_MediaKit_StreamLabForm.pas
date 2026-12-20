unit _181_MediaKit_StreamLabForm;

{ MediaKit Stream Lab - Lazarus/FPC demo for the MediaKit library.

  The UI is designed in _181_MediaKit_StreamLabForm.lfm. All runtime files
  live next to the executable and use the executable prefix:
    <prefix>_h264_aac.mp4 / _h265_opus.mp4 / _h264_flac.mkv / _h264_mp3.mp4
    <prefix>_out_<proto>_<tag>.<ext>  pulled file written by the self test
    <prefix>_run.log                  activity log
    <prefix>_screen.png               form screenshot on exit

  Modes:
    Self test  - start a built-in RTSP or RTMP server, push the selected
                 container file into it, pull it back into a container file.
    Serve      - publish the file into the built-in server and hold it for
                 an external player (for example ffplay / ffmpeg).
    Push to URL- use the pure Pascal client against an external RTSP/RTMP server.
    Pull from URL - pull an external stream into a container file.
  The same form has "-smoke" automation that runs four self tests and exits. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Graphics, Controls, Forms, StdCtrls, ExtCtrls,
  Z.Core, MediaKit.Container.Types, MediaKit.Stream,
  MediaKit.RTSP, MediaKit.RTMP;

type
  T181Log = class
  public
    Lines: TStringList;
    constructor Create;
    destructor Destroy; override;
    procedure Add(const AText: string);
    procedure SaveToFile(const APath: string);
  end;

  { Synchronous push runner executed on a worker thread. }
  T181PushRunner = class
  public
    Protocol: Integer; { 0 = RTMP, 1 = RTSP }
    Url: string;
    InFile: string;
    StopPtr: PBoolean;
    Done: Boolean;
    Ok: Boolean;
    Err: string;
    Stats: string;
    procedure Run;
  end;

  { Synchronous pull runner executed on a worker thread. }
  T181PullRunner = class
  public
    Protocol: Integer;
    Url: string;
    OutFile: string;
    Topology: TContainerFormat;
    StopPtr: PBoolean;
    Done: Boolean;
    Ok: Boolean;
    Err: string;
    Stats: string;
    Samples: Integer;
    InfoText: string;
    Sink: TContainerStreamSink;
    procedure Info(const AInfo: TStreamMediaInfo);
    procedure Sample(const ASample: TStreamSample);
    procedure Run;
  end;

  { Background operation chosen by Protocol + Mode. }
  T181Worker = class
  public
    Protocol: Integer;
    Mode: Integer; { 0=self, 1=serve, 2=push, 3=pull }
    Port: Integer;
    Url: string;
    InFile: string;
    OutFile: string;
    Topology: TContainerFormat;
    StopRequested: Boolean;
    Done: Boolean;
    Ok: Boolean;
    Cancelled: Boolean;
    Err: string;
    Summary: string;
    Samples: Integer;
    procedure RequestStop;
    procedure WaitForPushDone(AJob: T181PushRunner);
    procedure Run;
  end;

  T_181_MediaKit_StreamLabForm = class(TForm)
    HeaderPanel: TPanel;
    TitleLabel: TLabel;
    SubTitleLabel: TLabel;
    ConfigPanel: TPanel;
    lblProtocol: TLabel;
    cmbProtocol: TComboBox;
    lblMode: TLabel;
    cmbMode: TComboBox;
    lblFile: TLabel;
    cmbFile: TComboBox;
    lblPort: TLabel;
    edtPort: TEdit;
    lblUrl: TLabel;
    edtUrl: TEdit;
    ActionPanel: TPanel;
    btnStart: TButton;
    btnStop: TButton;
    lblStatus: TLabel;
    LogMemo: TMemo;
    PollTimer: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormShow(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure cmbProtocolChange(Sender: TObject);
    procedure cmbFileChange(Sender: TObject);
    procedure btnStartClick(Sender: TObject);
    procedure btnStopClick(Sender: TObject);
    procedure PollTimerTimer(Sender: TObject);
  private
    FExeFolder: string;
    FPrefix: string;
    FLogPath: string;
    FShotPath: string;
    FLog: T181Log;
    FWorker: T181Worker;
    FFiles: array of string;
    FLastOk: Boolean;
    FLastErr: string;
    FLastSummary: string;
    FLastSamples: Integer;
    FLastOutFile: string;
    FScreenshotSaved: Boolean;
    FSaved: Boolean;
    FSmokePass: Integer;
    FSmokeFail: Integer;
    procedure AppendLog(const AText: string);
    procedure LoadBundledFiles;
    procedure UpdateDefaultUrl;
    function StartCurrentJob(const AOutFile: string): Boolean;
    procedure FinishWorker;
    procedure WaitForWorker;
    procedure CaptureScreen;
    procedure SaveOutputs;
    procedure Check(ACond: Boolean; const AName: string);
    function FindFileIndex(const ASubstr: string): Integer;
    procedure SmokeRunOne(AProtocol: Integer; const AFileSubstr: string;
      APort: Integer; const AOutProto: string);
  public
    function RunSmoke: Integer;
  end;

var
  StreamLabForm: T_181_MediaKit_StreamLabForm;

implementation

{$R *.lfm}

{ -------------------------------------------------------------------------- }
{ T181Log                                                                     }
{ -------------------------------------------------------------------------- }

constructor T181Log.Create;
begin
  inherited Create;
  Lines := TStringList.Create;
end;

destructor T181Log.Destroy;
begin
  Lines.Free;
  inherited Destroy;
end;

procedure T181Log.Add(const AText: string);
begin
  Lines.Add(FormatDateTime('hh:nn:ss.zzz', Now) + '  ' + AText);
end;

procedure T181Log.SaveToFile(const APath: string);
begin
  try
    Lines.SaveToFile(APath);
  except
  end;
end;

{ -------------------------------------------------------------------------- }
{ T181PushRunner                                                              }
{ -------------------------------------------------------------------------- }

procedure T181PushRunner.Run;
var
  src: TContainerFileSource;
  rtmp: TRtmpClient;
  rtsp: TRTSPClient;
  errMsg: string;
begin
  Done := False;
  Ok := False;
  Err := '';
  Stats := '';
  src := TContainerFileSource.Create;
  try
    if not src.Open(InFile, errMsg) then
      begin
        Err := 'source open failed: ' + errMsg;
        Exit;
      end;
    if Protocol = 0 then
      begin
        rtmp := TRtmpClient.Create;
        try
          Ok := rtmp.Push(Url, src.Info, src, True, StopPtr, 5000, errMsg);
          if not Ok then Err := errMsg;
          Stats := rtmp.Stats;
        finally
          rtmp.Free;
        end;
      end
    else
      begin
        rtsp := TRTSPClient.Create;
        try
          Ok := rtsp.Push(Url, src.Info, src, True, StopPtr, 5000, errMsg);
          if not Ok then Err := errMsg;
          Stats := rtsp.Stats;
        finally
          rtsp.Free;
        end;
      end;
  finally
    src.Free;
    Done := True;
  end;
end;

{ -------------------------------------------------------------------------- }
{ T181PullRunner                                                              }
{ -------------------------------------------------------------------------- }

procedure T181PullRunner.Info(const AInfo: TStreamMediaInfo);
begin
  InfoText := StreamDescribeMediaInfo(AInfo);
  if OutFile <> '' then
    begin
      Sink := TContainerStreamSink.Create(Topology, OutFile);
      if not Sink.Open(AInfo) then
        if Err = '' then Err := 'sink open failed: ' + Sink.LastError;
    end;
end;

procedure T181PullRunner.Sample(const ASample: TStreamSample);
begin
  Inc(Samples);
  if (Sink <> nil) and (Err = '') then
    if not Sink.AddSample(ASample) then
      Err := Sink.LastError;
end;

procedure T181PullRunner.Run;
var
  rtmp: TRtmpClient;
  rtsp: TRTSPClient;
  rinfo: TStreamMediaInfo;
  errMsg: string;
begin
  Done := False;
  Ok := False;
  Err := '';
  Stats := '';
  Samples := 0;
  InfoText := '';
  Sink := nil;
  try
    if Protocol = 0 then
      begin
        rtmp := TRtmpClient.Create;
        try
          rtmp.OnInfo := @Info;
          rtmp.OnSample := @Sample;
          Ok := rtmp.Pull(Url, 1500, StopPtr, rinfo, errMsg);
          if not Ok then Err := errMsg;
          Stats := rtmp.Stats;
        finally
          rtmp.Free;
        end;
      end
    else
      begin
        rtsp := TRTSPClient.Create;
        try
          rtsp.OnInfo := @Info;
          rtsp.OnSample := @Sample;
          Ok := rtsp.Pull(Url, 1500, StopPtr, rinfo, errMsg);
          if not Ok then Err := errMsg;
          Stats := rtsp.Stats;
        finally
          rtsp.Free;
        end;
      end;
    if Sink <> nil then
      begin
        if not Sink.Finish then
          if Err = '' then Err := 'sink finish failed: ' + Sink.LastError;
      end;
  finally
    Sink.Free;
    Sink := nil;
    Done := True;
  end;
end;

{ -------------------------------------------------------------------------- }
{ T181Worker                                                                  }
{ -------------------------------------------------------------------------- }

procedure T181Worker.RequestStop;
begin
  StopRequested := True;
end;

procedure T181Worker.WaitForPushDone(AJob: T181PushRunner);
var
  t0: TTimeTick;
begin
  t0 := GetTimeTick;
  while (not AJob.Done) and (Integer(GetTimeTick - t0) < 15000) do
    Sleep(15);
end;

procedure T181Worker.Run;
var
  rtmpSrv: TRtmpServer;
  rtspSrv: TRTSPServer;
  pushJob: T181PushRunner;
  pullJob: T181PullRunner;
  localUrl: string;
  t0: TTimeTick;
  serverOk: Boolean;
begin
  Done := False;
  Ok := False;
  Cancelled := False;
  Err := '';
  Summary := '';
  Samples := 0;
  rtmpSrv := nil;
  rtspSrv := nil;
  try
    if Mode = 0 then
      begin
        { Self test: in-process server + push + pull. }
        serverOk := False;
        if Protocol = 0 then
          begin
            localUrl := 'rtmp://127.0.0.1:' + IntToStr(Port) + '/live/demo';
            rtmpSrv := TRtmpServer.Create;
            serverOk := rtmpSrv.Start('127.0.0.1', Port);
          end
        else
          begin
            localUrl := 'rtsp://127.0.0.1:' + IntToStr(Port) + '/live';
            rtspSrv := TRTSPServer.Create;
            serverOk := rtspSrv.Start('127.0.0.1', Port);
          end;
        if not serverOk then
          begin
            Err := Format('cannot listen on 127.0.0.1:%d', [Port]);
            Exit;
          end;
        pushJob := T181PushRunner.Create;
        try
          pushJob.Protocol := Protocol;
          pushJob.Url := localUrl;
          pushJob.InFile := InFile;
          pushJob.StopPtr := @StopRequested;
          TCompute.RunM_NP(@pushJob.Run);
          Sleep(350);
          if StopRequested then
            begin
              Cancelled := True;
              WaitForPushDone(pushJob);
              Exit;
            end;
          pullJob := T181PullRunner.Create;
          try
            pullJob.Protocol := Protocol;
            pullJob.Url := localUrl;
            pullJob.OutFile := OutFile;
            pullJob.Topology := Topology;
            pullJob.StopPtr := @StopRequested;
            pullJob.Run;
            Samples := pullJob.Samples;
            WaitForPushDone(pushJob);
            Ok := pushJob.Ok and pullJob.Ok;
            if not Ok then
              Err := 'push[' + pushJob.Err + '] pull[' + pullJob.Err + ']';
            Summary := Format('push(%s) pull(%s, samples=%d, info=%s)',
              [pushJob.Stats, pullJob.Stats, pullJob.Samples,
               pullJob.InfoText]);
          finally
            pullJob.Free;
          end;
        finally
          pushJob.Free;
        end;
      end
    else if Mode = 1 then
      begin
        { Serve: publish and hold the stream for an external player. }
        serverOk := False;
        if Protocol = 0 then
          begin
            localUrl := 'rtmp://127.0.0.1:' + IntToStr(Port) + '/live/demo';
            rtmpSrv := TRtmpServer.Create;
            serverOk := rtmpSrv.Start('127.0.0.1', Port);
          end
        else
          begin
            localUrl := 'rtsp://127.0.0.1:' + IntToStr(Port) + '/live';
            rtspSrv := TRTSPServer.Create;
            serverOk := rtspSrv.Start('127.0.0.1', Port);
          end;
        if not serverOk then
          begin
            Err := Format('cannot listen on 127.0.0.1:%d', [Port]);
            Exit;
          end;
        pushJob := T181PushRunner.Create;
        try
          pushJob.Protocol := Protocol;
          pushJob.Url := localUrl;
          pushJob.InFile := InFile;
          pushJob.StopPtr := @StopRequested;
          pushJob.Run;
          if not pushJob.Ok then Err := 'push failed: ' + pushJob.Err;
          Summary := Format('served at %s, push(%s); held 15s or until Stop',
            [localUrl, pushJob.Stats]);
          t0 := GetTimeTick;
          while (not StopRequested) and (Integer(GetTimeTick - t0) < 15000) do
            Sleep(50);
          Ok := pushJob.Ok and (not StopRequested);
          if StopRequested then Cancelled := True;
        finally
          pushJob.Free;
        end;
      end
    else if Mode = 2 then
      begin
        { Push to an external URL. }
        pushJob := T181PushRunner.Create;
        try
          pushJob.Protocol := Protocol;
          pushJob.Url := Url;
          pushJob.InFile := InFile;
          pushJob.StopPtr := @StopRequested;
          pushJob.Run;
          Ok := pushJob.Ok;
          Err := pushJob.Err;
          Summary := 'push ' + pushJob.Stats;
          if StopRequested then Cancelled := True;
        finally
          pushJob.Free;
        end;
      end
    else
      begin
        { Pull from an external URL into a local container file. }
        pullJob := T181PullRunner.Create;
        try
          pullJob.Protocol := Protocol;
          pullJob.Url := Url;
          pullJob.OutFile := OutFile;
          pullJob.Topology := Topology;
          pullJob.StopPtr := @StopRequested;
          pullJob.Run;
          Samples := pullJob.Samples;
          Ok := pullJob.Ok;
          Err := pullJob.Err;
          Summary := Format('pull samples=%d %s info=%s',
            [pullJob.Samples, pullJob.Stats, pullJob.InfoText]);
          if StopRequested then Cancelled := True;
        finally
          pullJob.Free;
        end;
      end;
  finally
    if rtmpSrv <> nil then
      begin
        rtmpSrv.Stop;
        rtmpSrv.Free;
      end;
    if rtspSrv <> nil then
      rtspSrv.Free;
    Done := True;
  end;
end;

{ -------------------------------------------------------------------------- }
{ Form                                                                        }
{ -------------------------------------------------------------------------- }

procedure T_181_MediaKit_StreamLabForm.FormCreate(Sender: TObject);
begin
  FExeFolder := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
  FPrefix := ChangeFileExt(ExtractFileName(ParamStr(0)), '');
  FLogPath := FExeFolder + FPrefix + '_run.log';
  FShotPath := FExeFolder + FPrefix + '_screen.png';
  FLog := T181Log.Create;
  FWorker := nil;
  FScreenshotSaved := False;
  FSaved := False;
  FSmokePass := 0;
  FSmokeFail := 0;
  FLastOk := False;
  FLastErr := '';
  FLastSummary := '';
  FLastSamples := 0;
  FLastOutFile := '';
  LoadBundledFiles;
  UpdateDefaultUrl;
  AppendLog('MediaKit Stream Lab started; exe folder=' + FExeFolder);
  AppendLog('Bundled startup files found: ' + IntToStr(Length(FFiles)));
  lblStatus.Caption := 'Ready. Choose protocol, mode and bundled file, then click Start.';
end;

procedure T_181_MediaKit_StreamLabForm.FormDestroy(Sender: TObject);
begin
  if FWorker <> nil then
    begin
      FWorker.RequestStop;
      FWorker := nil;
    end;
  SaveOutputs;
  FLog.Free;
  FLog := nil;
end;

procedure T_181_MediaKit_StreamLabForm.FormShow(Sender: TObject);
begin
  PollTimer.Enabled := True;
end;

procedure T_181_MediaKit_StreamLabForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
begin
  if FWorker <> nil then
    begin
      FWorker.RequestStop;
      FWorker := nil;
    end;
  SaveOutputs;
  CloseAction := caFree;
end;

procedure T_181_MediaKit_StreamLabForm.AppendLog(const AText: string);
begin
  if FLog <> nil then
    begin
      FLog.Add(AText);
      FLog.SaveToFile(FLogPath);
    end;
  if LogMemo <> nil then
    begin
      LogMemo.Lines.Add(AText);
      LogMemo.SelStart := Length(LogMemo.Text);
      LogMemo.SelLength := 0;
    end;
end;

procedure T_181_MediaKit_StreamLabForm.LoadBundledFiles;
var
  sr: TSearchRec;
  fname, ext: string;
  mask: string;
begin
  FFiles := nil;
  cmbFile.Items.Clear;
  mask := FPrefix + '_*.*';
  if FindFirst(FExeFolder + mask, faAnyFile, sr) = 0 then
    begin
      repeat
        if (sr.Attr and faDirectory) <> 0 then Continue;
        fname := sr.Name;
        if Pos(FPrefix + '_out_', fname) = 1 then Continue;
        if Pos(FPrefix + '_run', fname) = 1 then Continue;
        if Pos(FPrefix + '_screen', fname) = 1 then Continue;
        ext := LowerCase(ExtractFileExt(fname));
        if (ext = '.mp4') or (ext = '.mkv') then
          begin
            SetLength(FFiles, Length(FFiles) + 1);
            FFiles[High(FFiles)] := FExeFolder + fname;
            cmbFile.Items.Add(fname);
          end;
      until FindNext(sr) <> 0;
      FindClose(sr);
    end;
  if cmbFile.Items.Count > 0 then
    cmbFile.ItemIndex := 0;
end;

procedure T_181_MediaKit_StreamLabForm.UpdateDefaultUrl;
var
  port: Integer;
begin
  if (edtPort = nil) or (edtUrl = nil) or (cmbProtocol = nil) then Exit;
  port := StrToIntDef(Trim(edtPort.Text), 18631);
  if cmbProtocol.ItemIndex = 0 then
    edtUrl.Text := 'rtmp://127.0.0.1:' + IntToStr(port) + '/live/demo'
  else
    edtUrl.Text := 'rtsp://127.0.0.1:' + IntToStr(port) + '/live';
end;

procedure T_181_MediaKit_StreamLabForm.cmbProtocolChange(Sender: TObject);
var
  p: string;
begin
  if (edtPort = nil) or (edtUrl = nil) or (lblStatus = nil) or
    (cmbProtocol = nil) then Exit;
  p := Trim(edtPort.Text);
  if cmbProtocol.ItemIndex = 0 then
    begin
      if p = '18554' then edtPort.Text := '18631';
    end
  else
    begin
      if p = '18631' then edtPort.Text := '18554';
    end;
  UpdateDefaultUrl;
  if cmbProtocol.ItemIndex = 0 then
    lblStatus.Caption := 'Protocol RTMP selected. URL example: rtmp://127.0.0.1:18631/live/demo'
  else
    lblStatus.Caption := 'Protocol RTSP selected. URL example: rtsp://127.0.0.1:18554/live';
end;

procedure T_181_MediaKit_StreamLabForm.cmbFileChange(Sender: TObject);
begin
  if (lblStatus = nil) or (cmbFile = nil) then Exit;
  if (cmbFile.ItemIndex >= 0) and (cmbFile.ItemIndex < Length(FFiles)) then
    lblStatus.Caption := 'Selected: ' + ExtractFileName(FFiles[cmbFile.ItemIndex]);
end;

function T_181_MediaKit_StreamLabForm.FindFileIndex(const ASubstr: string): Integer;
var
  i: Integer;
begin
  Result := -1;
  for i := 0 to cmbFile.Items.Count - 1 do
    if Pos(LowerCase(ASubstr), LowerCase(cmbFile.Items[i])) > 0 then
      begin
        Result := i;
        Exit;
      end;
end;

function T_181_MediaKit_StreamLabForm.StartCurrentJob(
  const AOutFile: string): Boolean;
var
  proto: string;
  idx, port: Integer;
begin
  Result := False;
  if FWorker <> nil then
    begin
      lblStatus.Caption := 'A job is already running; wait or click Stop.';
      Exit;
    end;
  idx := cmbFile.ItemIndex;
  if (idx < 0) or (idx >= Length(FFiles)) then
    begin
      AppendLog('ERROR: no bundled media file selected.');
      lblStatus.Caption := 'No bundled media file selected.';
      Exit;
    end;
  port := StrToIntDef(Trim(edtPort.Text), 0);
  if (cmbMode.ItemIndex in [0, 1]) and ((port < 1) or (port > 65535)) then
    begin
      AppendLog('ERROR: invalid port ' + edtPort.Text);
      lblStatus.Caption := 'Invalid port.';
      Exit;
    end;
  FWorker := T181Worker.Create;
  FWorker.Protocol := cmbProtocol.ItemIndex;
  FWorker.Mode := cmbMode.ItemIndex;
  FWorker.Port := port;
  FWorker.InFile := FFiles[idx];
  FWorker.OutFile := AOutFile;
  FWorker.Url := Trim(edtUrl.Text);
  if SameText(ExtractFileExt(FFiles[idx]), '.mkv') then
    FWorker.Topology := cfMKV
  else
    FWorker.Topology := cfMP4;
  FLastOk := False;
  FLastErr := '';
  FLastSummary := '';
  FLastSamples := 0;
  FLastOutFile := AOutFile;
  proto := LowerCase(cmbProtocol.Items[cmbProtocol.ItemIndex]);
  if cmbProtocol.ItemIndex = 0 then proto := 'rtmp' else proto := 'rtsp';
  AppendLog(Format('START protocol=%s mode=%s file=%s port=%d url=%s out=%s',
    [proto, cmbMode.Items[cmbMode.ItemIndex], ExtractFileName(FFiles[idx]),
     port, FWorker.Url, ExtractFileName(AOutFile)]));
  lblStatus.Caption := Format('Running %s / %s ...', [proto,
    cmbMode.Items[cmbMode.ItemIndex]]);
  btnStart.Enabled := False;
  btnStop.Enabled := True;
  TCompute.RunM_NP(@FWorker.Run);
  Result := True;
end;

procedure T_181_MediaKit_StreamLabForm.btnStartClick(Sender: TObject);
var
  proto, tagName, ext, outFile: string;
  idx: Integer;
begin
  idx := cmbFile.ItemIndex;
  if (idx < 0) or (idx >= Length(FFiles)) then
    begin
      AppendLog('ERROR: no bundled media file selected.');
      lblStatus.Caption := 'No bundled media file selected.';
      Exit;
    end;
  proto := 'rtmp';
  if cmbProtocol.ItemIndex <> 0 then proto := 'rtsp';
  tagName := ChangeFileExt(ExtractFileName(FFiles[idx]), '');
  if Pos(FPrefix + '_', tagName) = 1 then
    Delete(tagName, 1, Length(FPrefix) + 1);
  ext := ExtractFileExt(FFiles[idx]);
  if cmbMode.ItemIndex in [0, 3] then
    outFile := FExeFolder + FPrefix + '_out_' + proto + '_' + tagName + ext
  else
    outFile := '';
  StartCurrentJob(outFile);
end;

procedure T_181_MediaKit_StreamLabForm.btnStopClick(Sender: TObject);
begin
  if FWorker <> nil then
    begin
      FWorker.RequestStop;
      lblStatus.Caption := 'Stopping ...';
      AppendLog('STOP requested by user.');
    end;
end;

procedure T_181_MediaKit_StreamLabForm.FinishWorker;
var
  w: T181Worker;
  msg: string;
begin
  if FWorker = nil then Exit;
  w := FWorker;
  if not w.Done then Exit;
  FWorker := nil;
  FLastOk := w.Ok;
  FLastErr := w.Err;
  FLastSummary := w.Summary;
  FLastSamples := w.Samples;
  if w.Cancelled then
    begin
      msg := 'CANCELLED: ' + w.Summary;
      AppendLog(msg);
      lblStatus.Caption := msg;
    end
  else if w.Ok then
    begin
      msg := 'OK: ' + w.Summary;
      AppendLog(msg);
      lblStatus.Caption := msg;
    end
  else
    begin
      msg := 'FAILED: ' + w.Err + ' | ' + w.Summary;
      AppendLog(msg);
      lblStatus.Caption := 'FAILED: ' + w.Err;
    end;
  w.Free;
  btnStart.Enabled := True;
  btnStop.Enabled := False;
end;

procedure T_181_MediaKit_StreamLabForm.PollTimerTimer(Sender: TObject);
begin
  if (FWorker <> nil) and FWorker.Done then
    FinishWorker;
end;

procedure T_181_MediaKit_StreamLabForm.WaitForWorker;
var
  t0: TTimeTick;
begin
  t0 := GetTimeTick;
  while (FWorker <> nil) and (not FWorker.Done) and
    (Integer(GetTimeTick - t0) < 30000) do
    begin
      Application.ProcessMessages;
      Sleep(10);
    end;
  if (FWorker <> nil) and FWorker.Done then
    FinishWorker;
end;

procedure T_181_MediaKit_StreamLabForm.CaptureScreen;
var
  bmp: Graphics.TBitmap;
  png: Graphics.TPortableNetworkGraphic;
begin
  if FScreenshotSaved then Exit;
  if not HandleAllocated then Exit;
  try
    Application.ProcessMessages;
    bmp := Graphics.TBitmap.Create;
    png := Graphics.TPortableNetworkGraphic.Create;
    try
      GetFormImage(bmp);
      if (bmp.Width > 0) and (bmp.Height > 0) then
        begin
          png.Assign(bmp);
          png.SaveToFile(FShotPath);
          FScreenshotSaved := True;
        end;
    finally
      png.Free;
      bmp.Free;
    end;
  except
    on E: Exception do
      AppendLog('screenshot failed: ' + E.Message);
  end;
end;

procedure T_181_MediaKit_StreamLabForm.SaveOutputs;
begin
  if FSaved then Exit;
  FSaved := True;
  if FLog <> nil then
    FLog.SaveToFile(FLogPath);
  CaptureScreen;
end;

procedure T_181_MediaKit_StreamLabForm.Check(ACond: Boolean;
  const AName: string);
begin
  if ACond then
    begin
      Inc(FSmokePass);
      AppendLog('SMOKE PASS: ' + AName);
    end
  else
    begin
      Inc(FSmokeFail);
      AppendLog('SMOKE FAIL: ' + AName);
    end;
end;

procedure T_181_MediaKit_StreamLabForm.SmokeRunOne(AProtocol: Integer;
  const AFileSubstr: string; APort: Integer; const AOutProto: string);
var
  idx: Integer;
  tagName, ext, outFile: string;
begin
  idx := FindFileIndex(AFileSubstr);
  if idx < 0 then
    begin
      Check(False, AOutProto + ' bundled file ' + AFileSubstr);
      Exit;
    end;
  cmbProtocol.ItemIndex := AProtocol;
  cmbMode.ItemIndex := 0;
  cmbFile.ItemIndex := idx;
  edtPort.Text := IntToStr(APort);
  UpdateDefaultUrl;
  Application.ProcessMessages;
  tagName := ChangeFileExt(ExtractFileName(FFiles[idx]), '');
  if Pos(FPrefix + '_', tagName) = 1 then
    Delete(tagName, 1, Length(FPrefix) + 1);
  ext := ExtractFileExt(FFiles[idx]);
  outFile := FExeFolder + FPrefix + '_out_' + AOutProto + '_' + tagName + ext;
  DeleteFile(outFile);
  if not StartCurrentJob(outFile) then
    begin
      Check(False, AOutProto + ' self start ' + AFileSubstr);
      Exit;
    end;
  WaitForWorker;
  Check(FLastOk and (FLastSamples > 0) and FileExists(outFile),
    Format('%s self %s (ok=%s samples=%d out=%s err=%s)', [AOutProto,
      AFileSubstr, BoolToStr(FLastOk, True), FLastSamples,
      ExtractFileName(outFile), FLastErr]));
  Sleep(150);
end;

function T_181_MediaKit_StreamLabForm.RunSmoke: Integer;
begin
  FSmokePass := 0;
  FSmokeFail := 0;
  PollTimer.Enabled := True;
  AppendLog('=== SMOKE START ===');
  SmokeRunOne(0, 'h264_aac', 18641, 'rtmp');
  SmokeRunOne(0, 'h265_opus', 18642, 'rtmp');
  SmokeRunOne(1, 'h264_flac', 18541, 'rtsp');
  SmokeRunOne(1, 'h264_mp3', 18542, 'rtsp');
  AppendLog(Format('SUMMARY pass=%d fail=%d', [FSmokePass, FSmokeFail]));
  SaveOutputs;
  if FSmokeFail = 0 then
    Result := 0
  else
    Result := 1;
end;

end.
