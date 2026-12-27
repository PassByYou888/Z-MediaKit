program _184_MediaKit_ContainerAnatomyLab;

{ Z-MediaKit demo _184_MediaKit_ContainerAnatomyLab. See README in this folder. }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Interfaces, Forms, LCLProc,
  _184_MediaKit_ContainerAnatomyLabForm;
{$R *.res}

var
  DemoForm: TContainerAnatomyLabForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'Z-MediaKit Demo';
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TContainerAnatomyLabForm, DemoForm);
  DemoForm.Show;
  Application.ProcessMessages;
  if SameText(ParamStr(1), '-smoke') then
    begin
      ExitCode := DemoForm.RunSmoke;
      Halt(ExitCode);
    end;
  Application.Run;
end.