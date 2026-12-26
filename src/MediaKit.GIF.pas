{ Public facade for the Z-GIF pure Pascal GIF codec.

  Convenience API on top of MediaKit.GIF.Types / LZW / Decoder / Encoder.
  Decoding produces Z.MemoryRaster.TMRaster frames; encoding accepts TMRaster
  frames and returns a standard GIF89a byte stream. }
unit MediaKit.GIF;

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Z.Core, Z.MemoryRaster,
  MediaKit.GIF.Types, MediaKit.GIF.LZW,
  MediaKit.GIF.Decoder, MediaKit.GIF.Encoder;

type
  TRasterArray = array of TMRaster;

{ ---- Format sniffing ---- }
function GIFIsGIF(AData: Pointer; ASize: Integer): Boolean;
function GIFIsGIFBytes(const AData: TBytes): Boolean;
function GIFIsGIFFile(const AFileName: string): Boolean;

{ ---- Decoding ---- }
function GIFInfoFromMemory(AData: Pointer; ASize: Integer): TGIFInfo;
function GIFInfoFromBytes(const AData: TBytes): TGIFInfo;
function GIFInfoFromFile(const AFileName: string): TGIFInfo;

function GIFToRaster(AData: Pointer; ASize: Integer; AFrameIndex: Integer = 0): TMRaster;
function GIFBytesToRaster(const AData: TBytes; AFrameIndex: Integer = 0): TMRaster;
function GIFFileToRaster(const AFileName: string; AFrameIndex: Integer = 0): TMRaster;

{ Returns every frame as a raster; caller owns (DisposeObject) each entry. }
function GIFToRasters(AData: Pointer; ASize: Integer): TRasterArray;
function GIFBytesToRasters(const AData: TBytes): TRasterArray;
function GIFFileToRasters(const AFileName: string): TRasterArray;

{ ---- Encoding ---- }
function RasterToGIFBytes(ARaster: TMRaster; ADither: Boolean = False): TBytes;
function RastersToGIFBytes(const ARasters: array of TMRaster;
  ADelayCs: Integer = GIFDefaultDelayCs; ALoopCount: Integer = 0;
  ADither: Boolean = False): TBytes;
function RasterToGIFFile(const AFileName: string; ARaster: TMRaster;
  ADither: Boolean = False): Int64;
function RastersToGIFFile(const AFileName: string; const ARasters: array of TMRaster;
  ADelayCs: Integer = GIFDefaultDelayCs; ALoopCount: Integer = 0;
  ADither: Boolean = False): Int64;

implementation

function GIFIsGIF(AData: Pointer; ASize: Integer): Boolean;
var
  p: PByte;
begin
  Result := False;
  if (AData = nil) or (ASize < 6) then
    Exit;
  p := PByte(AData);
  Result := (p[0] = Ord('G')) and (p[1] = Ord('I')) and (p[2] = Ord('F')) and
    (p[3] = Ord('8')) and ((p[4] = Ord('7')) or (p[4] = Ord('9'))) and
    (p[5] = Ord('a'));
end;

function GIFIsGIFBytes(const AData: TBytes): Boolean;
begin
  if Length(AData) = 0 then
    Result := False
  else
    Result := GIFIsGIF(@AData[0], Length(AData));
end;

function GIFIsGIFFile(const AFileName: string): Boolean;
var
  fs: TFileStream;
  hdr: array [0 .. 5] of Byte;
begin
  Result := False;
  if not FileExists(AFileName) then
    Exit;
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    if fs.Size >= 6 then
      begin
        fs.ReadBuffer(hdr[0], 6);
        Result := GIFIsGIF(@hdr[0], 6);
      end;
  finally
    fs.Free;
  end;
end;

function GIFInfoFromMemory(AData: Pointer; ASize: Integer): TGIFInfo;
var
  dec: TGIFDecoder;
  buf: TBytes;
begin
  if (AData = nil) or (ASize <= 0) then
    raise EGIFError.Create('GIF decode: empty data');
  SetLength(buf, ASize);
  Move(AData^, buf[0], ASize);
  dec := TGIFDecoder.Create;
  try
    dec.LoadFromMemory(buf);
    Result := dec.Info;
  finally
    DisposeObject(dec);
  end;
end;

function GIFInfoFromBytes(const AData: TBytes): TGIFInfo;
begin
  if Length(AData) = 0 then
    raise EGIFError.Create('GIF decode: empty data');
  Result := GIFInfoFromMemory(@AData[0], Length(AData));
end;

function GIFInfoFromFile(const AFileName: string): TGIFInfo;
var
  dec: TGIFDecoder;
begin
  dec := TGIFDecoder.Create;
  try
    dec.LoadFromFile(AFileName);
    Result := dec.Info;
  finally
    DisposeObject(dec);
  end;
end;

function GIFToRaster(AData: Pointer; ASize: Integer; AFrameIndex: Integer): TMRaster;
var
  dec: TGIFDecoder;
  buf: TBytes;
begin
  if (AData = nil) or (ASize <= 0) then
    raise EGIFError.Create('GIF decode: empty data');
  SetLength(buf, ASize);
  Move(AData^, buf[0], ASize);
  dec := TGIFDecoder.Create;
  try
    dec.LoadFromMemory(buf);
    Result := dec.RenderFrameRaster(AFrameIndex);
  finally
    DisposeObject(dec);
  end;
end;

function GIFBytesToRaster(const AData: TBytes; AFrameIndex: Integer): TMRaster;
begin
  if Length(AData) = 0 then
    raise EGIFError.Create('GIF decode: empty data');
  Result := GIFToRaster(@AData[0], Length(AData), AFrameIndex);
end;

function GIFFileToRaster(const AFileName: string; AFrameIndex: Integer): TMRaster;
var
  dec: TGIFDecoder;
begin
  dec := TGIFDecoder.Create;
  try
    dec.LoadFromFile(AFileName);
    Result := dec.RenderFrameRaster(AFrameIndex);
  finally
    DisposeObject(dec);
  end;
end;

function GIFToRasters(AData: Pointer; ASize: Integer): TRasterArray;
var
  dec: TGIFDecoder;
  buf: TBytes;
  i, n: Integer;
begin
  Result := nil;
  if (AData = nil) or (ASize <= 0) then
    raise EGIFError.Create('GIF decode: empty data');
  SetLength(buf, ASize);
  Move(AData^, buf[0], ASize);
  dec := TGIFDecoder.Create;
  try
    dec.LoadFromMemory(buf);
    n := dec.FrameCount;
    SetLength(Result, n);
    for i := 0 to n - 1 do
      Result[i] := dec.RenderFrameRaster(i);
  finally
    DisposeObject(dec);
  end;
end;

function GIFBytesToRasters(const AData: TBytes): TRasterArray;
begin
  if Length(AData) = 0 then
    raise EGIFError.Create('GIF decode: empty data');
  Result := GIFToRasters(@AData[0], Length(AData));
end;

function GIFFileToRasters(const AFileName: string): TRasterArray;
var
  fs: TFileStream;
  buf: TBytes;
  n: Int64;
begin
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    n := fs.Size;
    if n <= 0 then
      raise EGIFError.Create('GIF decode: empty file');
    SetLength(buf, Integer(n));
    fs.ReadBuffer(buf[0], Integer(n));
  finally
    fs.Free;
  end;
  Result := GIFBytesToRasters(buf);
end;

function RasterToGIFBytes(ARaster: TMRaster; ADither: Boolean): TBytes;
begin
  Result := EncodeRasterToGIFBytes(ARaster, GIFDefaultDelayCs, ADither);
end;

function RastersToGIFBytes(const ARasters: array of TMRaster;
  ADelayCs: Integer; ALoopCount: Integer; ADither: Boolean): TBytes;
var
  enc: TGIFEncoder;
  opt: TGIFEncoderOptions;
  i: Integer;
begin
  if Length(ARasters) = 0 then
    raise EGIFError.Create('GIF encode: no rasters given');
  enc := TGIFEncoder.Create;
  try
    opt := enc.Options;
    opt.Dither := ADither;
    opt.LoopCount := ALoopCount;
    enc.Options := opt;
    for i := 0 to High(ARasters) do
      enc.AddFrame(ARasters[i], ADelayCs);
    Result := enc.EncodeToBytes;
  finally
    DisposeObject(enc);
  end;
end;

function RasterToGIFFile(const AFileName: string; ARaster: TMRaster;
  ADither: Boolean): Int64;
var
  data: TBytes;
  fs: TFileStream;
begin
  data := RasterToGIFBytes(ARaster, ADither);
  fs := TFileStream.Create(AFileName, fmCreate);
  try
    if Length(data) > 0 then
      fs.WriteBuffer(data[0], Length(data));
  finally
    fs.Free;
  end;
  Result := Length(data);
end;

function RastersToGIFFile(const AFileName: string; const ARasters: array of TMRaster;
  ADelayCs: Integer; ALoopCount: Integer; ADither: Boolean): Int64;
var
  data: TBytes;
  fs: TFileStream;
begin
  data := RastersToGIFBytes(ARasters, ADelayCs, ALoopCount, ADither);
  fs := TFileStream.Create(AFileName, fmCreate);
  try
    if Length(data) > 0 then
      fs.WriteBuffer(data[0], Length(data));
  finally
    fs.Free;
  end;
  Result := Length(data);
end;

end.