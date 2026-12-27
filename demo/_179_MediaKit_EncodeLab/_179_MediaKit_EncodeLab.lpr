program _179_MediaKit_EncodeLab;

{ MediaKit Encode Lab - Lazarus/FPC demo for the MediaKit library.

  UI lives in _179_MediaKit_EncodeLabForm.lfm; this file only starts LCL.
  Runtime inputs are read from the executable folder:
    <exe_prefix>_h264.h264  raw H.264 Annex-B clip
    <exe_prefix>_h265.h265  raw H.265 Annex-B clip
    <exe_prefix>_mp3.mp3    raw MP3 stream
  Encoding writes:
    <exe_prefix>_encoded.mp4  (H.264 + MP3)
    <exe_prefix>_encoded.mkv  (H.265 + MP3)
  On exit the form writes <exe_prefix>_run.log and <exe_prefix>_screen.png.

  -smoke runs both encoders, probes the outputs, saves log + screenshot and
  exits with 0 only if both files exist and probe cleanly. }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Interfaces, Forms, LCLProc,
  _179_MediaKit_EncodeLabForm;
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
  Application.Title := 'MediaKit Encode Lab';
  LLogger := TExcLogger.Create;
  Application.OnException := @LLogger.Handle;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(T_179_MediaKit_EncodeLabForm, EncodeLabForm);
  EncodeLabForm.Show;
  Application.ProcessMessages;

  if SameText(ParamStr(1), '-smoke') then
    begin
      ExitCode := EncodeLabForm.RunSmoke;
      LLogger.Free;
      Halt(ExitCode);
    end;

  Application.Run;
  LLogger.Free;
end.
