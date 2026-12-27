program _181_MediaKit_StreamLab;

{ MediaKit Stream Lab - Lazarus/FPC demo for the MediaKit library.

  UI lives in _181_MediaKit_StreamLabForm.lfm. The streaming engines are
  src\MediaKit.RTSP.pas and src\MediaKit.RTMP.pas:
  pure Pascal RTSP/RTMP push + pull + in-process servers for H.264, H.265,
  MP3, AAC, FLAC and Opus.

  Bundled startup media next to the exe (copied from the MediaKit demo):
    <prefix>_h264_aac.mp4    H.264 + AAC
    <prefix>_h265_opus.mp4   H.265 + Opus (Enhanced RTMP)
    <prefix>_h264_flac.mkv   H.264 + FLAC (Enhanced RTMP)
    <prefix>_h264_mp3.mp4    H.264 + MP3
  Exit files written next to the exe:
    <prefix>_run.log, <prefix>_screen.png, and pulled <prefix>_out_*.mp4/.mkv

  -smoke runs four in-process self push/pull tests (RTMP H.264+AAC,
  RTMP H.265+Opus, RTSP H.264+FLAC, RTSP H.264+MP3), saves the log and
  screenshot next to the exe and exits with 0 when all checks pass. }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Interfaces, Forms, LCLProc,
  _181_MediaKit_StreamLabForm;
{$R *.res}

type
  TExcLogger = class
  public
    procedure Handle(Sender: TObject; E: Exception);
  end;

procedure TExcLogger.Handle(Sender: TObject; E: Exception);
var
  F: TextFile;
  LPath: string;
begin
  LPath := ExtractFilePath(ParamStr(0)) +
    ChangeFileExt(ExtractFileName(ParamStr(0)), '') + '_exception.log';
  AssignFile(F, LPath);
  try
    if FileExists(LPath) then
      Append(F)
    else
      Rewrite(F);
    WriteLn(F, FormatDateTime('hh:nn:ss.zzz', Now), '  ', E.ClassName, ': ',
      E.Message);
    DumpExceptionBackTrace(F);
    CloseFile(F);
  except
  end;
end;

var
  LLogger: TExcLogger;
begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'MediaKit Stream Lab';
  LLogger := TExcLogger.Create;
  Application.OnException := @LLogger.Handle;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(T_181_MediaKit_StreamLabForm, StreamLabForm);
  StreamLabForm.Show;
  Application.ProcessMessages;

  if SameText(ParamStr(1), '-smoke') then
    begin
      ExitCode := StreamLabForm.RunSmoke;
      LLogger.Free;
      Halt(ExitCode);
    end;

  Application.Run;
  LLogger.Free;
end.