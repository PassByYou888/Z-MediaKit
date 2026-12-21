unit _183_MediaKit_NalToolkitLabForm;

{ Demo 183 - MediaKit NAL & Stream Toolkit.
  Exercises the shared MediaKit.Stream byte helpers: Base64/Hex round trips,
  length-prefixed NAL pack/split, H.264/H.265 NAL classification and
  parameter-set extraction from Annex-B streams. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls,
  MediaKitDemoBase, MediaKit.Container.Types, MediaKit.Stream;

type
  TNalToolkitLabForm = class(TMediaKitDemoForm)
  private
    procedure ActionRunAll(Sender: TObject);
    procedure ActionTextCodecs(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; override;
  end;

implementation

function MakeBytes(const A: array of Byte): TBytes;
var
  i: Integer;
begin
  SetLength(Result, Length(A));
  for i := 0 to High(A) do
    Result[i] := A[i];
end;

function MakeAnnexB(const ANals: array of TBytes): TBytes;
var
  i, j, pos: Integer;
begin
  Result := nil;
  for i := 0 to High(ANals) do
    begin
      pos := Length(Result);
      SetLength(Result, pos + 4 + Length(ANals[i]));
      Result[pos] := 0; Result[pos + 1] := 0;
      Result[pos + 2] := 0; Result[pos + 3] := 1;
      for j := 0 to High(ANals[i]) do
        Result[pos + 4 + j] := ANals[i][j];
    end;
end;

constructor TNalToolkitLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit NAL & Stream Toolkit',
    'Base64/Hex, length-prefixed NAL pack/split, H.264/H.265 NAL classification and parameter extraction',
    'Verify the wire-level helpers shared by RTSP, RTMP and the container layer.',
    'Click "Run All Checks" to run every round-trip test, or "Text Codecs" for Base64/Hex only (also "-smoke").');
  AddButton('Run All Checks', @ActionRunAll);
  AddButton('Base64 / Hex Only', @ActionTextCodecs);
end;

procedure TNalToolkitLabForm.ActionTextCodecs(Sender: TObject);
var
  raw, back: TBytes;
  b64, hex: string;
begin
  BeginRun('Base64 / Hex Round Trip');
  raw := MakeBytes([$00, $01, $02, $41, $42, $7F, $80, $FF]);
  b64 := StreamBase64Encode(raw);
  hex := StreamHexEncode(raw);
  LogLine('input   : ' + StreamHexEncode(raw));
  LogLine('base64  : ' + b64);
  LogLine('hex     : ' + hex);
  Check(StreamBase64Decode(b64, back) and BytesEqual(back, raw), 'base64-roundtrip', b64);
  Check(StreamHexDecode(hex, back) and BytesEqual(back, raw), 'hex-roundtrip', hex);
  Check(not StreamBase64Decode('***', back), 'base64 rejects invalid text', 'rejected');
  Check(not StreamHexDecode('zz', back), 'hex rejects invalid text', 'rejected');
  EndRun;
end;

procedure TNalToolkitLabForm.ActionRunAll(Sender: TObject);
var
  raw, back, blob, annex: TBytes;
  nals, outNals, spsList, ppsList: TBytesArray;
  vps, sps, pps: TBytes;
  b64, hex: string;
  i, nCount: Integer;
  same: Boolean;
begin
  BeginRun('NAL Toolkit Full Check');

  raw := MakeBytes([$00, $01, $02, $41, $42, $7F, $80, $FF]);
  b64 := StreamBase64Encode(raw);
  hex := StreamHexEncode(raw);
  Check(StreamBase64Decode(b64, back) and BytesEqual(back, raw), 'base64-roundtrip', b64);
  Check(StreamHexDecode(hex, back) and BytesEqual(back, raw), 'hex-roundtrip', hex);
  Check(not StreamBase64Decode('***', back), 'base64 rejects invalid text', 'rejected');
  Check(not StreamHexDecode('zz', back), 'hex rejects invalid text', 'rejected');

  SetLength(nals, 4);
  nals[0] := MakeBytes([$67, $42, $00, $1E, $A5]);       // H.264 SPS
  nals[1] := MakeBytes([$68, $CE, $3C, $80]);             // H.264 PPS
  nals[2] := MakeBytes([$65, $88, $84, $00, $33]);        // H.264 IDR slice
  nals[3] := MakeBytes([$41, $9A, $24, $6C]);             // H.264 non-key slice
  blob := StreamPackLengthPrefixed(nals, 4);
  LogLine(Format('packed 4 NALs into %d bytes (4-byte big-endian lengths)', [Length(blob)]));
  Check(StreamSplitLengthPrefixed(blob, 4, outNals), 'split-length-prefixed', 'ok');
  Check(Length(outNals) = Length(nals), 'nal-count', IntToStr(Length(outNals)));
  same := Length(outNals) = Length(nals);
  if same then
    for i := 0 to High(nals) do
      if not BytesEqual(outNals[i], nals[i]) then
        same := False;
  Check(same, 'nal payload equality', 'byte-for-byte');
  Check((Length(outNals) > 0) and (StreamNalType(ckH264, outNals[0]) = 7), 'H.264 SPS nal type', '7');
  Check((Length(outNals) > 1) and (StreamNalType(ckH264, outNals[1]) = 8), 'H.264 PPS nal type', '8');
  Check((Length(outNals) > 2) and StreamIsKeyNal(ckH264, outNals[2]), 'H.264 IDR is key', 'true');
  Check((Length(outNals) > 3) and not StreamIsKeyNal(ckH264, outNals[3]), 'H.264 slice is not key', 'false');
  nCount := Length(StreamFilterNals(outNals, 5, 5));
  Check(nCount = 1, 'filter NAL range 5..5', IntToStr(nCount));

  SetLength(nals, 2);
  nals[0] := MakeBytes([$67, $42, $00, $1E]);
  nals[1] := MakeBytes([$68, $CE, $3C, $80]);
  annex := StreamPackLengthPrefixed(nals, 4);
  Check(StreamExtractH264Params(annex, spsList, ppsList), 'extract H.264 params', 'ok');
  Check((Length(spsList) = 1) and (Length(ppsList) = 1), 'H.264 param counts',
    Format('sps=%d pps=%d', [Length(spsList), Length(ppsList)]));
  Check((Length(spsList) > 0) and (StreamNalType(ckH264, spsList[0]) = 7), 'extracted SPS type', '7');

  SetLength(nals, 3);
  nals[0] := MakeBytes([$40, $01, $0C, $01]);  // H.265 VPS (32)
  nals[1] := MakeBytes([$42, $01, $01, $60]);  // H.265 SPS (33)
  nals[2] := MakeBytes([$44, $01, $C1, $72]);  // H.265 PPS (34)
  annex := StreamPackLengthPrefixed(nals, 4);
  Check(StreamExtractH265Params(annex, vps, sps, pps), 'extract H.265 params', 'ok');
  Check((Length(vps) > 0) and (Length(sps) > 0) and (Length(pps) > 0),
    'H.265 param presence', Format('vps=%d sps=%d pps=%d', [Length(vps), Length(sps), Length(pps)]));
  Check(StreamNalType(ckH265, vps) = 32, 'H.265 VPS type', IntToStr(StreamNalType(ckH265, vps)));
  Check(StreamNalType(ckH265, sps) = 33, 'H.265 SPS type', IntToStr(StreamNalType(ckH265, sps)));
  Check(StreamIsKeyNal(ckH265, MakeBytes([$26, $01])), 'H.265 IDR_W_RADL (19) is key', 'true');
  Check(not StreamIsKeyNal(ckH265, MakeBytes([$02, $01])), 'H.265 TRAIL_R (1) is not key', 'false');

  EndRun;
end;

function TNalToolkitLabForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.