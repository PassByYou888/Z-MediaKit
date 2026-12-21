unit _179_MediaKit_EncodeLabForm;

{ MediaKit Encode Lab - UI and encoding workflow.

  PURPOSE
    Demonstrate the refactored MediaKit library by turning raw H.264,
    H.265 and MP3 assets in the executable folder into standard MP4 and MKV
    files, then probing the produced containers.

  CLICK PATH
    1) Edit _179_MediaKit_EncodeLabForm.lfm in the Lazarus form designer.
    2) Run _179_MediaKit_EncodeLab.exe from ..\binary (or any copied folder
       that also contains the three input assets).
    3) Click "Encode MP4 (H.264 + MP3)" and/or "Encode MKV (H.265 + MP3)".
    4) Click "Probe Outputs" to print container/stream metadata.
    5) On close the demo writes <exe_prefix>_run.log and <exe_prefix>_screen.png
       into the executable folder. "-smoke" runs steps 3-4 automatically. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, Types,
  Controls, Forms, Graphics, StdCtrls, ExtCtrls, Dialogs,
  Z.Core, MediaKit.Container.Types, MediaKit.Container;

type
  T_179_MediaKit_EncodeLabForm = class(TForm)
    HeaderPanel: TPanel;
    TitleLabel: TLabel;
    SubTitleLabel: TLabel;
    ControlPanel: TPanel;
    btnEncodeMp4: TButton;
    btnEncodeMkv: TButton;
    btnEncodeAll: TButton;
    btnProbe: TButton;
    StatusPanel: TPanel;
    lblStatus: TLabel;
    MemoLog: TMemo;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure btnEncodeMp4Click(Sender: TObject);
    procedure btnEncodeMkvClick(Sender: TObject);
    procedure btnEncodeAllClick(Sender: TObject);
    procedure btnProbeClick(Sender: TObject);
  private
    FInput264: string;
    FInput265: string;
    FInputMp3: string;
    FOutMp4: string;
    FOutMkv: string;
    FLogPath: string;
    FShotPath: string;
    FSaved: Boolean;
    FFailCount: Integer;
    FPassCount: Integer;
    function ExeFolder: string;
    function ExePrefix: string;
    procedure Log(const AMsg: string);
    procedure Check(Cond: Boolean; const ACheckName: string);
    function EncodeMp4: Boolean;
    function EncodeMkv: Boolean;
    function ProbeOutputs: Boolean;
    procedure SaveOutputs;
  public
    function RunSmoke: Integer;
  end;

var
  EncodeLabForm: T_179_MediaKit_EncodeLabForm;

implementation

{$R *.lfm}

function LocalFileLen(const AFileName: string): Int64;
var
  fs: TFileStream;
begin
  Result := 0;
  if not FileExists(AFileName) then Exit;
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := fs.Size;
  finally
    fs.Free;
  end;
end;

function T_179_MediaKit_EncodeLabForm.ExeFolder: string;
begin
  Result := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
end;

function T_179_MediaKit_EncodeLabForm.ExePrefix: string;
begin
  Result := ChangeFileExt(ExtractFileName(ParamStr(0)), '');
end;

procedure T_179_MediaKit_EncodeLabForm.Log(const AMsg: string);
begin
  MemoLog.Lines.Add(FormatDateTime('hh:nn:ss.zzz', Now) + '  ' + AMsg);
  MemoLog.SelStart := MemoLog.GetTextLen;
  MemoLog.SelLength := 0;
  Application.ProcessMessages;
end;

procedure T_179_MediaKit_EncodeLabForm.Check(Cond: Boolean;
  const ACheckName: string);
begin
  if Cond then
    begin
      Inc(FPassCount);
      Log('[PASS] ' + ACheckName);
    end
  else
    begin
      Inc(FFailCount);
      Log('[FAIL] ' + ACheckName);
    end;
end;

procedure T_179_MediaKit_EncodeLabForm.FormCreate(Sender: TObject);
var
  Prefix: string;
begin
  Prefix := ExePrefix;
  FInput264 := ExeFolder + Prefix + '_h264.h264';
  FInput265 := ExeFolder + Prefix + '_h265.h265';
  FInputMp3 := ExeFolder + Prefix + '_mp3.mp3';
  FOutMp4 := ExeFolder + Prefix + '_encoded.mp4';
  FOutMkv := ExeFolder + Prefix + '_encoded.mkv';
  FLogPath := ExeFolder + Prefix + '_run.log';
  FShotPath := ExeFolder + Prefix + '_screen.png';
  FSaved := False;

  MemoLog.Lines.Clear;
  MemoLog.Lines.Add('PURPOSE');
  MemoLog.Lines.Add('  Mux raw H.264/H.265 video + MP3 audio into standard MP4 and MKV');
  MemoLog.Lines.Add('  containers with the native MediaKit library (no FFmpeg call).');
  MemoLog.Lines.Add('');
  MemoLog.Lines.Add('CLICK PATH');
  MemoLog.Lines.Add('  1) Click "Encode MP4 (H.264 + MP3)" -> writes *_encoded.mp4');
  MemoLog.Lines.Add('  2) Click "Encode MKV (H.265 + MP3)" -> writes *_encoded.mkv');
  MemoLog.Lines.Add('  3) Click "Encode Both" to run both encoders in sequence.');
  MemoLog.Lines.Add('  4) Click "Probe Outputs" to print container/stream metadata.');
  MemoLog.Lines.Add('  5) Copy the exe + input assets to any folder: all paths are relative.');
  MemoLog.Lines.Add('');
  MemoLog.Lines.Add('INPUTS (next to executable)');
  MemoLog.Lines.Add('  ' + ExtractFileName(FInput264));
  MemoLog.Lines.Add('  ' + ExtractFileName(FInput265));
  MemoLog.Lines.Add('  ' + ExtractFileName(FInputMp3));
  MemoLog.Lines.Add('  present: h264=' + BoolToStr(FileExists(FInput264), True) +
    ' h265=' + BoolToStr(FileExists(FInput265), True) +
    ' mp3=' + BoolToStr(FileExists(FInputMp3), True));
  MemoLog.Lines.Add('');
  lblStatus.Caption := 'Ready. Inputs and outputs live in the executable folder.';
end;

procedure T_179_MediaKit_EncodeLabForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
begin
  SaveOutputs;
end;

procedure T_179_MediaKit_EncodeLabForm.FormDestroy(Sender: TObject);
begin
  if not FSaved then
    SaveOutputs;
end;

function T_179_MediaKit_EncodeLabForm.EncodeMp4: Boolean;
var
  err, desc: string;
  t0: TTimeTick;
begin
  Result := False;
  lblStatus.Caption := 'Encoding MP4 (H.264 + MP3)...';
  Application.ProcessMessages;
  Log('Encode MP4: input=' + ExtractFileName(FInput264) + ' + ' +
    ExtractFileName(FInputMp3));
  if not FileExists(FInput264) then
    begin
      Log('[FAIL] missing input: ' + ExtractFileName(FInput264));
      Inc(FFailCount);
      Exit;
    end;
  if not FileExists(FInputMp3) then
    begin
      Log('[FAIL] missing input: ' + ExtractFileName(FInputMp3));
      Inc(FFailCount);
      Exit;
    end;
  t0 := GetTimeTick;
  if ContainerMuxRawFiles(cfMP4, FInput264, FInputMp3, FOutMp4, 30, 1, err) then
    begin
      Log(Format('MP4 written: %s  size=%d bytes  elapsed=%d ms',
        [ExtractFileName(FOutMp4), LocalFileLen(FOutMp4),
         GetTimeTick - t0]));
      if ContainerProbeFile(FOutMp4, desc) then
        Log(desc);
      Result := True;
    end
  else
    begin
      Log('[FAIL] MP4 mux failed: ' + err);
      Inc(FFailCount);
    end;
  Check(Result, 'MP4 encode (H.264 + MP3)');
  lblStatus.Caption := 'MP4 encode finished.';
end;

function T_179_MediaKit_EncodeLabForm.EncodeMkv: Boolean;
var
  err, desc: string;
  t0: TTimeTick;
begin
  Result := False;
  lblStatus.Caption := 'Encoding MKV (H.265 + MP3)...';
  Application.ProcessMessages;
  Log('Encode MKV: input=' + ExtractFileName(FInput265) + ' + ' +
    ExtractFileName(FInputMp3));
  if not FileExists(FInput265) then
    begin
      Log('[FAIL] missing input: ' + ExtractFileName(FInput265));
      Inc(FFailCount);
      Exit;
    end;
  if not FileExists(FInputMp3) then
    begin
      Log('[FAIL] missing input: ' + ExtractFileName(FInputMp3));
      Inc(FFailCount);
      Exit;
    end;
  t0 := GetTimeTick;
  if ContainerMuxRawFiles(cfMKV, FInput265, FInputMp3, FOutMkv, 30, 1, err) then
    begin
      Log(Format('MKV written: %s  size=%d bytes  elapsed=%d ms',
        [ExtractFileName(FOutMkv), LocalFileLen(FOutMkv),
         GetTimeTick - t0]));
      if ContainerProbeFile(FOutMkv, desc) then
        Log(desc);
      Result := True;
    end
  else
    begin
      Log('[FAIL] MKV mux failed: ' + err);
      Inc(FFailCount);
    end;
  Check(Result, 'MKV encode (H.265 + MP3)');
  lblStatus.Caption := 'MKV encode finished.';
end;

function T_179_MediaKit_EncodeLabForm.ProbeOutputs: Boolean;
var
  desc: string;
  okMp4, okMkv: Boolean;
begin
  Result := False;
  lblStatus.Caption := 'Probing outputs...';
  Application.ProcessMessages;
  okMp4 := FileExists(FOutMp4) and ContainerProbeFile(FOutMp4, desc);
  if okMp4 then
    begin
      Log('PROBE ' + ExtractFileName(FOutMp4) + ':');
      Log(desc);
    end
  else
    Log('[FAIL] cannot probe ' + ExtractFileName(FOutMp4));
  okMkv := FileExists(FOutMkv) and ContainerProbeFile(FOutMkv, desc);
  if okMkv then
    begin
      Log('PROBE ' + ExtractFileName(FOutMkv) + ':');
      Log(desc);
    end
  else
    Log('[FAIL] cannot probe ' + ExtractFileName(FOutMkv));
  Check(okMp4, 'probe MP4 output');
  Check(okMkv, 'probe MKV output');
  Result := okMp4 and okMkv;
  lblStatus.Caption := 'Probe finished.';
end;

procedure T_179_MediaKit_EncodeLabForm.SaveOutputs;
var
  bmp: Graphics.TBitmap;
  png: Graphics.TPortableNetworkGraphic;
begin
  if FSaved then
    Exit;
  FSaved := True;
  try
    MemoLog.Lines.Add('');
    MemoLog.Lines.Add(Format('SUMMARY pass=%d fail=%d', [FPassCount, FFailCount]));
    MemoLog.Lines.SaveToFile(FLogPath);
  except
  end;
  try
    if HandleAllocated then
      begin
        bmp := Graphics.TBitmap.Create;
        png := Graphics.TPortableNetworkGraphic.Create;
        try
          GetFormImage(bmp);
          if (bmp.Width > 0) and (bmp.Height > 0) then
            begin
              png.Assign(bmp);
              png.SaveToFile(FShotPath);
            end;
        finally
          png.Free;
          bmp.Free;
        end;
      end;
  except
  end;
end;

procedure T_179_MediaKit_EncodeLabForm.btnEncodeMp4Click(Sender: TObject);
begin
  EncodeMp4;
end;

procedure T_179_MediaKit_EncodeLabForm.btnEncodeMkvClick(Sender: TObject);
begin
  EncodeMkv;
end;

procedure T_179_MediaKit_EncodeLabForm.btnEncodeAllClick(Sender: TObject);
begin
  EncodeMp4;
  EncodeMkv;
  ProbeOutputs;
end;

procedure T_179_MediaKit_EncodeLabForm.btnProbeClick(Sender: TObject);
begin
  ProbeOutputs;
end;

function T_179_MediaKit_EncodeLabForm.RunSmoke: Integer;
begin
  FPassCount := 0;
  FFailCount := 0;
  EncodeMp4;
  EncodeMkv;
  ProbeOutputs;
  Application.ProcessMessages;
  SaveOutputs;
  if FPassCount >= 4 then
    Result := 0
  else
    Result := 1;
end;

end.
