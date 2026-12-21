unit _180_MediaKit_MoviePlayerForm;

{ MediaKit Movie Player - UI and native playback controller.

  PURPOSE
    Play the MP4/MKV movies produced by the MediaKit encode demo with a
    pure Pascal pipeline: TContainerReaderBase demux, native H.264/H.265
    decoders, native MP3/AAC/FLAC/Opus
    audio decoders, MiniAudio output device. The playback
    clock is owned by the audio device and falls back to wall time after the
    sound track ends or when no device is available (ported from the
    Player3 AV sync model).

  CLICK PATH
    1) Choose a movie from the drop-down list.
    2) Click "Open" to demux and pre-decode it.
    3) Click "Play" (button turns into Pause); drag "Seek" to reposition;
       drag "Volume" to change gain; click "Stop" to rewind.
    4) On exit the form writes <exe_prefix>_run.log and <exe_prefix>_screen.png
       into the executable folder. "-smoke" automates all of the above. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, Types,
  Controls, Forms, Graphics, StdCtrls, ExtCtrls, ComCtrls, Dialogs,
  Z.Core, Z.MemoryRaster, MediaKit.Container.Types, MediaKit.Player;

type
  T_180_MediaKit_MoviePlayerForm = class(TForm)
    HeaderPanel: TPanel;
    TitleLabel: TLabel;
    SubTitleLabel: TLabel;
    BottomPanel: TPanel;
    FilePanel: TPanel;
    lblFile: TLabel;
    cmbFile: TComboBox;
    btnOpen: TButton;
    btnPlay: TButton;
    btnStop: TButton;
    lblTime: TLabel;
    SeekPanel: TPanel;
    lblSeek: TLabel;
    trkSeek: TTrackBar;
    lblPos: TLabel;
    VolPanel: TPanel;
    lblVol: TLabel;
    trkVol: TTrackBar;
    lblInfo: TLabel;
    StagePanel: TPanel;
    PaintBox: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormShow(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure btnOpenClick(Sender: TObject);
    procedure btnPlayClick(Sender: TObject);
    procedure btnStopClick(Sender: TObject);
    procedure cmbFileChange(Sender: TObject);
    procedure trkSeekChange(Sender: TObject);
    procedure trkVolChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
    procedure PaintBoxPaint(Sender: TObject);
  private
    FPlayer: TContainerPlayer;
    FBitmap: Graphics.TBitmap;
    FFrameValid: Boolean;
    FLastPaintedIndex: Integer;
    FUpdatingUI: Boolean;
    FSaved: Boolean;
    FScreenshotSaved: Boolean;
    FShownOnce: Boolean;
    FFiles: array[0..7] of string;
    FLog: TStringList;
    FLogPath: string;
    FShotPath: string;
    FSmokePass: Integer;
    FSmokeFail: Integer;
    function ExeFolder: string;
    function ExePrefix: string;
    procedure Log(const AMsg: string);
    procedure Check(Cond: Boolean; const ACheckName: string);
    function SelectedFileName: string;
    procedure OpenSelected;
    procedure UpdateLabels;
    procedure SyncBitmap(Src: TMRaster);
    procedure CaptureScreen;
    procedure SaveOutputs;
    procedure Pump(Milliseconds: Integer);
  public
    function RunSmoke: Integer;
  end;

var
  MoviePlayerForm: T_180_MediaKit_MoviePlayerForm;

implementation

{$R *.lfm}

function T_180_MediaKit_MoviePlayerForm.ExeFolder: string;
begin
  Result := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
end;

function T_180_MediaKit_MoviePlayerForm.ExePrefix: string;
begin
  Result := ChangeFileExt(ExtractFileName(ParamStr(0)), '');
end;

function PlayerStateName(AState: TContainerPlayerState): string;
begin
  case AState of
    cpsClosed: Result := 'closed';
    cpsReady: Result := 'ready';
    cpsPlaying: Result := 'playing';
    cpsPaused: Result := 'paused';
    cpsEnded: Result := 'ended';
  else
    Result := 'unknown';
  end;
end;

procedure T_180_MediaKit_MoviePlayerForm.Log(const AMsg: string);
begin
  if FLog <> nil then
    FLog.Add(FormatDateTime('hh:nn:ss.zzz', Now) + '  ' + AMsg);
end;

procedure T_180_MediaKit_MoviePlayerForm.Check(Cond: Boolean;
  const ACheckName: string);
begin
  if Cond then
    begin
      Inc(FSmokePass);
      Log('[PASS] ' + ACheckName);
    end
  else
    begin
      Inc(FSmokeFail);
      Log('[FAIL] ' + ACheckName);
    end;
end;

function T_180_MediaKit_MoviePlayerForm.SelectedFileName: string;
var
  idx: Integer;
begin
  idx := cmbFile.ItemIndex;
  if (idx < 0) or (idx > High(FFiles)) then
    idx := 0;
  Result := ExeFolder + FFiles[idx];
end;

procedure T_180_MediaKit_MoviePlayerForm.FormCreate(Sender: TObject);
var
  Prefix: string;
begin
  Prefix := ExePrefix;
  FFiles[0] := Prefix + '_h264.mp4';
  FFiles[1] := Prefix + '_h265.mkv';
  FFiles[2] := Prefix + '_h265.mp4';
  FFiles[3] := Prefix + '_h264.mkv';
  FFiles[4] := Prefix + '_h264_aac.mp4';
  FFiles[5] := Prefix + '_h265_aac.mkv';
  FFiles[6] := Prefix + '_h264_flac.mkv';
  FFiles[7] := Prefix + '_h265_opus.mp4';
  FLogPath := ExeFolder + Prefix + '_run.log';
  FShotPath := ExeFolder + Prefix + '_screen.png';
  FSaved := False;
  FScreenshotSaved := False;
  FShownOnce := False;
  FFrameValid := False;
  FLastPaintedIndex := -1;
  FPlayer := TContainerPlayer.Create;
  FBitmap := Graphics.TBitmap.Create;
  FLog := TStringList.Create;
  FSmokePass := 0;
  FSmokeFail := 0;

  Log('PURPOSE: native MP4/MKV movie player (H.264/H.265 + MP3/AAC/FLAC/Opus, MiniAudio, audio-master sync).');
  Log('CLICK PATH: choose movie -> Open -> Play (Pause) -> drag Seek / Volume -> Stop.');
  Log('Bundled movies:');
  Log('  ' + FFiles[0]);
  Log('  ' + FFiles[1]);
  Log('  ' + FFiles[2]);
  Log('  ' + FFiles[3]);
  Log('  ' + FFiles[4]);
  Log('  ' + FFiles[5]);
  Log('  ' + FFiles[6]);
  Log('  ' + FFiles[7]);
  cmbFile.ItemIndex := 0;
  btnPlay.Caption := 'Play';
  lblInfo.Caption := 'no movie opened';
end;

procedure T_180_MediaKit_MoviePlayerForm.FormShow(Sender: TObject);
begin
  if FShownOnce then
    Exit;
  FShownOnce := True;
  OpenSelected;
end;

procedure T_180_MediaKit_MoviePlayerForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
begin
  SaveOutputs;
end;

procedure T_180_MediaKit_MoviePlayerForm.FormDestroy(Sender: TObject);
begin
  if not FSaved then
    SaveOutputs;
  if FPlayer <> nil then
    FPlayer.Free;
  if FBitmap <> nil then
    FBitmap.Free;
  if FLog <> nil then
    FLog.Free;
end;

procedure T_180_MediaKit_MoviePlayerForm.UpdateLabels;
var
  pos, dur: Double;
  function FmtTime(const Sec: Double): string;
  var
    ms, totalSec, m, s, tenth: Integer;
  begin
    totalSec := Trunc(Sec);
    m := totalSec div 60;
    s := totalSec mod 60;
    tenth := Trunc((Sec - totalSec) * 10);
    if tenth > 9 then tenth := 9;
    ms := tenth;
    Result := Format('%.2d:%.2d.%d', [m, s, ms]);
  end;
begin
  if FPlayer = nil then
    Exit;
  pos := FPlayer.PositionSeconds;
  dur := FPlayer.DurationSeconds;
  FUpdatingUI := True;
  try
    lblTime.Caption := FmtTime(pos) + ' / ' + FmtTime(dur);
    lblPos.Caption := Format('%.3f s', [pos]);
    if dur > 0 then
      trkSeek.Position := Round(pos / dur * 1000)
    else
      trkSeek.Position := 0;
    if FPlayer.HasVideo then
      lblInfo.Caption := Format('%s %dx%d  frames=%d/%d  presented=%d  dropped=%d  state=%s  device=%s',
        [CodecKindName(FPlayer.VideoInfo.Codec), FPlayer.VideoWidth,
         FPlayer.VideoHeight, FPlayer.PresentedFrames,
         FPlayer.DecodedVideoFrameCount, FPlayer.PresentedFrames,
         FPlayer.DroppedFrames, PlayerStateName(FPlayer.State),
         BoolToStr(FPlayer.AudioDeviceReady, True)])
    else
      lblInfo.Caption := 'audio-only movie  state=playing';
  finally
    FUpdatingUI := False;
  end;
end;

procedure T_180_MediaKit_MoviePlayerForm.SyncBitmap(Src: TMRaster);
var
  y, w, h: Integer;
  s, d: PByte;
begin
  if (Src = nil) or (Src.Width <= 0) or (Src.Height <= 0) then
    Exit;
  w := Src.Width;
  h := Src.Height;
  Src.ReadyBits;
  FBitmap.PixelFormat := pf32bit;
  if (FBitmap.Width <> w) or (FBitmap.Height <> h) then
    begin
      FBitmap.SetSize(w, h);
      FBitmap.PixelFormat := pf32bit;
    end;
  for y := 0 to h - 1 do
    begin
      s := PByte(Src.ScanLine[y]);
      d := PByte(FBitmap.ScanLine[y]);
      Move(s^, d^, w * SizeOf(TRColor));
    end;
  FFrameValid := True;
end;

procedure T_180_MediaKit_MoviePlayerForm.PaintBoxPaint(Sender: TObject);
var
  r, dst: TRect;
  sw, sh: Integer;
begin
  PaintBox.Canvas.Brush.Color := clBlack;
  PaintBox.Canvas.FillRect(PaintBox.ClientRect);
  if not FFrameValid then
    begin
      PaintBox.Canvas.Font.Color := clSilver;
      PaintBox.Canvas.Font.Height := -20;
      PaintBox.Canvas.TextOut(20, 20,
        'No video frame yet - choose a movie, click Open, then Play.');
      Exit;
    end;
  sw := FBitmap.Width;
  sh := FBitmap.Height;
  if (sw <= 0) or (sh <= 0) then
    Exit;
  r := PaintBox.ClientRect;
  if r.Right <= r.Left then
    Exit;
  if r.Bottom <= r.Top then
    Exit;
  if Int64(r.Right - r.Left) * sh > Int64(r.Bottom - r.Top) * sw then
    begin
      dst.Left := r.Left + ((r.Right - r.Left) - (r.Bottom - r.Top) * sw div sh) div 2;
      dst.Right := dst.Left + (r.Bottom - r.Top) * sw div sh;
      dst.Top := r.Top;
      dst.Bottom := r.Bottom;
    end
  else
    begin
      dst.Left := r.Left;
      dst.Right := r.Right;
      dst.Top := r.Top + ((r.Bottom - r.Top) - (r.Right - r.Left) * sh div sw) div 2;
      dst.Bottom := dst.Top + (r.Right - r.Left) * sh div sw;
    end;
  PaintBox.Canvas.StretchDraw(dst, FBitmap);
end;

procedure T_180_MediaKit_MoviePlayerForm.OpenSelected;
var
  FileName: string;
begin
  if FPlayer = nil then
    Exit;
  FileName := SelectedFileName;
  Timer1.Enabled := False;
  FFrameValid := False;
  FLastPaintedIndex := -1;
  FBitmap.SetSize(0, 0);
  lblInfo.Caption := 'opening ' + ExtractFileName(FileName) + ' ...';
  Application.ProcessMessages;
  Log('Open: ' + ExtractFileName(FileName));
  if not FPlayer.OpenFile(FileName) then
    begin
      Log('[FAIL] open failed: ' + FPlayer.LastError);
      lblInfo.Caption := 'Open failed: ' + FPlayer.LastError;
      btnPlay.Caption := 'Play';
      PaintBox.Invalidate;
      Exit;
    end;
  Log(Format('Opened: container=%s video=%s %dx%d frames=%d audio=%s %dHz ch=%d pcm=%d duration=%.3fs',
    [ExtractFileName(FileName), CodecKindName(FPlayer.VideoInfo.Codec),
     FPlayer.VideoWidth, FPlayer.VideoHeight,
     FPlayer.DecodedVideoFrameCount, CodecKindName(FPlayer.AudioInfo.Codec),
     FPlayer.AudioSampleRate, FPlayer.AudioChannels, FPlayer.AudioFrameCount,
     FPlayer.DurationSeconds]));
  btnPlay.Caption := 'Play';
  Timer1.Enabled := True;
  UpdateLabels;
  PaintBox.Invalidate;
end;

procedure T_180_MediaKit_MoviePlayerForm.btnOpenClick(Sender: TObject);
begin
  OpenSelected;
end;

procedure T_180_MediaKit_MoviePlayerForm.btnPlayClick(Sender: TObject);
begin
  if FPlayer = nil then
    Exit;
  if FPlayer.State = cpsClosed then
    begin
      OpenSelected;
      Exit;
    end;
  if FPlayer.State = cpsPlaying then
    begin
      FPlayer.Pause;
      btnPlay.Caption := 'Play';
      Log(Format('Pause at %.3f s', [FPlayer.PositionSeconds]));
    end
  else
    begin
      if not FPlayer.Play then
        Log('[FAIL] Play: ' + FPlayer.LastError)
      else
        Log('Play');
      if FPlayer.State = cpsPlaying then
        btnPlay.Caption := 'Pause'
      else
        btnPlay.Caption := 'Play';
    end;
  Timer1.Enabled := True;
  UpdateLabels;
end;

procedure T_180_MediaKit_MoviePlayerForm.btnStopClick(Sender: TObject);
begin
  if FPlayer = nil then
    Exit;
  FPlayer.Stop;
  btnPlay.Caption := 'Play';
  FFrameValid := False;
  FLastPaintedIndex := -1;
  PaintBox.Invalidate;
  Log('Stop');
  UpdateLabels;
end;

procedure T_180_MediaKit_MoviePlayerForm.cmbFileChange(Sender: TObject);
begin
  if FPlayer <> nil then
    if FPlayer.State <> cpsPlaying then
      lblInfo.Caption := 'selected: ' + ExtractFileName(SelectedFileName) +
        '  (click Open)';
end;

procedure T_180_MediaKit_MoviePlayerForm.trkSeekChange(Sender: TObject);
var
  target: Double;
begin
  if FUpdatingUI or (FPlayer = nil) then
    Exit;
  if FPlayer.State = cpsClosed then
    Exit;
  if FPlayer.DurationSeconds <= 0 then
    Exit;
  target := (trkSeek.Position / 1000.0) * FPlayer.DurationSeconds;
  FPlayer.Seek(target);
  if FPlayer.State = cpsPaused then
    begin
      FPlayer.Update;
      if FPlayer.CurrentFrame <> nil then
        begin
          SyncBitmap(FPlayer.CurrentFrame);
          FLastPaintedIndex := FPlayer.ShownFrameIndex;
          PaintBox.Invalidate;
        end;
    end;
  UpdateLabels;
end;

procedure T_180_MediaKit_MoviePlayerForm.trkVolChange(Sender: TObject);
begin
  if FPlayer <> nil then
    FPlayer.Volume := trkVol.Position / 100.0;
end;

procedure T_180_MediaKit_MoviePlayerForm.Timer1Timer(Sender: TObject);
begin
  if FPlayer = nil then
    Exit;
  if (FPlayer.State = cpsPlaying) or (FPlayer.State = cpsPaused) then
    if FPlayer.State = cpsPlaying then
      FPlayer.Update;
  if FPlayer.CurrentFrame <> nil then
    begin
      if (not FFrameValid) or (FPlayer.ShownFrameIndex <> FLastPaintedIndex) then
        begin
          SyncBitmap(FPlayer.CurrentFrame);
          FLastPaintedIndex := FPlayer.ShownFrameIndex;
          PaintBox.Invalidate;
        end;
    end;
  if FPlayer.State = cpsEnded then
    begin
      btnPlay.Caption := 'Play';
      if FPlayer.HasVideo then
        btnPlay.Caption := 'Replay';
    end;
  UpdateLabels;
end;

procedure T_180_MediaKit_MoviePlayerForm.Pump(Milliseconds: Integer);
var
  t0: TTimeTick;
begin
  t0 := GetTimeTick;
  while GetTimeTick - t0 < TTimeTick(Milliseconds) do
    begin
      Application.ProcessMessages;
      TThread.Sleep(5);
    end;
end;

procedure T_180_MediaKit_MoviePlayerForm.CaptureScreen;
var
  bmp: Graphics.TBitmap;
  png: Graphics.TPortableNetworkGraphic;
begin
  if FScreenshotSaved then
    Exit;
  if not HandleAllocated then
    Exit;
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
      Log('screenshot failed: ' + E.Message);
  end;
end;

procedure T_180_MediaKit_MoviePlayerForm.SaveOutputs;
begin
  if FSaved then
    Exit;
  FSaved := True;
  try
    FLog.Add(Format('SUMMARY pass=%d fail=%d', [FSmokePass, FSmokeFail]));
    FLog.SaveToFile(FLogPath);
  except
  end;
  CaptureScreen;
end;

function T_180_MediaKit_MoviePlayerForm.RunSmoke: Integer;
var
  t0: TTimeTick;
  pausePos: Double;
  beforeShown: Integer;
  i: Integer;
  ExpectedAudio: array[4..7] of TCodecKind;
begin
  FSmokePass := 0;
  FSmokeFail := 0;
  Timer1.Enabled := True;

  { Movie 0: H.264 + MP3 in MP4, play to end. }
  cmbFile.ItemIndex := 0;
  OpenSelected;
  Check((FPlayer <> nil) and (FPlayer.State in [cpsReady, cpsPaused]), 'open H.264 MP4');
  Check((FPlayer <> nil) and (FPlayer.HasVideo) and (FPlayer.DecodedVideoFrameCount > 0),
    'H.264 video predecoded');
  Check((FPlayer <> nil) and (FPlayer.HasAudio) and (FPlayer.AudioFrameCount > 0),
    'MP3 audio predecoded');
  Check(FPlayer.Play, 'Play H.264 MP4');
  Pump(1500);
  Check(FPlayer.PositionSeconds > 0.8, 'A/V clock advances');
  Check(FPlayer.PresentedFrames > 5, 'video frames presented while playing');
  Check(FPlayer.CurrentFrame <> nil, 'video raster available for paint');
  t0 := GetTimeTick;
  while (not FPlayer.Ended) and (GetTimeTick - t0 < 9000) do
    begin
      Application.ProcessMessages;
      TThread.Sleep(10);
    end;
  Check(FPlayer.Ended, 'H.264 MP4 reached end');
  Check(FPlayer.PresentedFrames >= 60, 'H.264 MP4 presented most frames');
  Log(Format('H.264 MP4 stats: presented=%d dropped=%d duration=%.3f pos=%.3f',
    [FPlayer.PresentedFrames, FPlayer.DroppedFrames, FPlayer.DurationSeconds,
     FPlayer.PositionSeconds]));

  { Seek / pause / resume / stop. }
  beforeShown := FPlayer.PresentedFrames;
  Check(FPlayer.Seek(1.0), 'Seek to 1.0 s');
  FPlayer.Update;
  Check(FPlayer.CurrentFrame <> nil, 'paused seek shows a frame');

  { Movie 1: H.265 + MP3 in MKV, play for the demo screenshot. }
  cmbFile.ItemIndex := 1;
  OpenSelected;
  Check((FPlayer <> nil) and (FPlayer.State in [cpsReady, cpsPaused]), 'open H.265 MKV');
  Check((FPlayer <> nil) and (FPlayer.HasVideo) and (FPlayer.DecodedVideoFrameCount > 0),
    'H.265 video predecoded');
  Check(FPlayer.Play, 'Play H.265 MKV');
  Pump(1800);
  Check(FPlayer.PositionSeconds > 0.8, 'H.265 clock advances');
  Check(FPlayer.PresentedFrames > 10, 'H.265 frames presented');
  Check(FPlayer.CurrentFrame <> nil, 'H.265 raster available');
  FPlayer.Pause;
  btnPlay.Caption := 'Play';
  pausePos := FPlayer.PositionSeconds;
  Pump(300);
  Check(Abs(FPlayer.PositionSeconds - pausePos) < 0.08, 'clock frozen while paused');
  UpdateLabels;
  PaintBox.Invalidate;
  Application.ProcessMessages;
  CaptureScreen;
  FPlayer.Play;
  Pump(500);
  Check(FPlayer.PositionSeconds > pausePos + 0.2, 'resume advances clock');
  FPlayer.Stop;
  Check(FPlayer.PositionSeconds < 0.05, 'Stop rewinds to zero');
  Log(Format('H.265 MKV stats: presented=%d dropped=%d duration=%.3f',
    [FPlayer.PresentedFrames, FPlayer.DroppedFrames, FPlayer.DurationSeconds]));
  if beforeShown < 0 then ;

  { Movies 4..7: AAC / FLAC / Opus audio tracks predecode. }
  ExpectedAudio[4] := ckAAC;
  ExpectedAudio[5] := ckAAC;
  ExpectedAudio[6] := ckFLAC;
  ExpectedAudio[7] := ckOpus;
  for i := 4 to 7 do
    begin
      cmbFile.ItemIndex := i;
      OpenSelected;
      Check((FPlayer <> nil) and (FPlayer.State in [cpsReady, cpsPaused]),
        'open extra movie ' + ExtractFileName(SelectedFileName));
      Check((FPlayer <> nil) and FPlayer.HasVideo and
        (FPlayer.DecodedVideoFrameCount > 0),
        'video predecoded: ' + ExtractFileName(SelectedFileName));
      Check((FPlayer <> nil) and FPlayer.HasAudio and
        (FPlayer.AudioFrameCount > 0) and
        (FPlayer.AudioInfo.Codec = ExpectedAudio[i]),
        'audio predecoded: ' + ExtractFileName(SelectedFileName));
    end;

  SaveOutputs;
  if FSmokeFail = 0 then
    Result := 0
  else
    Result := 1;
end;

end.
