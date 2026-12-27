program _180_MediaKit_MoviePlayer;

{ MediaKit Movie Player - Lazarus/FPC demo for the MediaKit library.

  UI lives in _180_MediaKit_MoviePlayerForm.lfm. The player library is
  src\MediaKit.Player.pas: native H.264/H.265 video decode,
  native MP3 decode, MiniAudio device output, and audio-master A/V sync.

  Bundled movies in the executable folder (created by the encode demo or
  copied there by the build):
    <prefix>_h264.mp4   H.264 + MP3 in MP4
    <prefix>_h265.mkv   H.265 + MP3 in MKV
    <prefix>_h265.mp4   H.265 + MP3 in MP4
    <prefix>_h264.mkv   H.264 + MP3 in MKV
  Exit files written next to the exe:
    <prefix>_run.log, <prefix>_screen.png

  -smoke opens the bundled movies, plays, pauses, seeks, stops, checks the
  presented frame count / A/V clock, saves log + screenshot and exits. }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Interfaces, Forms, LCLProc,
  _180_MediaKit_MoviePlayerForm;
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
  Application.Title := 'MediaKit Movie Player';
  LLogger := TExcLogger.Create;
  Application.OnException := @LLogger.Handle;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(T_180_MediaKit_MoviePlayerForm,
    MoviePlayerForm);
  MoviePlayerForm.Show;
  Application.ProcessMessages;

  if SameText(ParamStr(1), '-smoke') then
    begin
      ExitCode := MoviePlayerForm.RunSmoke;
      LLogger.Free;
      Halt(ExitCode);
    end;

  Application.Run;
  LLogger.Free;
end.
