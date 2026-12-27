program _187_MediaKit_AudioCodecMatrixLab;

{ Z-MediaKit demo _187_MediaKit_AudioCodecMatrixLab. See README in this folder. }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Interfaces, Forms, LCLProc,
  _187_MediaKit_AudioCodecMatrixLabForm;
{$R *.res}

var
  DemoForm: TAudioCodecMatrixLabForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'Z-MediaKit Demo';
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TAudioCodecMatrixLabForm, DemoForm);
  DemoForm.Show;
  Application.ProcessMessages;
  if SameText(ParamStr(1), '-smoke') then
    begin
      ExitCode := DemoForm.RunSmoke;
      Halt(ExitCode);
    end;
  Application.Run;
end.