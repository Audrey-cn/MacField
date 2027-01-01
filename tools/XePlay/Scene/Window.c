// SPDX-License-Identifier: MIT
// XePlay Direct. One sampled frame, verified before the swap chain presents.
#define COBJMACROS
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

#define CHECK(call) do { HRESULT hr = (call); if (FAILED(hr)) { \
    fprintf(stderr, "%s: %08lx\n", #call, (unsigned long)hr); return 2; } } while (0)

enum { W = 160, H = 96, SCALE = 2 };
static UINT pixels[H][W];

// A sunset over two ridges. BGRA bytes in little-endian memory.
static UINT landscape(int x, int y) {
    int dx = x - 104, dy = y - 39;
    int ridge = 65 - abs(x % 80 - 40) / 2;
    int front = 55 + abs((x + 17) % 100 - 50) / 2;
    if (y >= front) return 0xff11243du;
    if (y >= ridge) return 0xff344f75u;
    if (dx * dx + dy * dy < 24 * 24 && (y < 39 || y % 6 > 1))
        return 0xffffdb79u;
    if (y > 42) return 0xffed7881u;
    if (y > 28) return 0xffbd608bu;
    if (y > 16) return 0xff684b88u;
    return 0xff353964u;
}

static const char shader[] =
    "Texture2D picture : register(t0); SamplerState pointSampler : register(s0);"
    "float4 vs(uint i:SV_VertexID):SV_Position {"
    "return float4(i==2?3:-1,i==1?3:-1,0,1);}"
    "float4 ps(float4 pos:SV_Position):SV_Target {"
    "return picture.Sample(pointSampler,pos.xy/float2(320,192));}";

int main(void) {
    setbuf(stdout, NULL);
    IDXGIFactory *factory;
    CHECK(CreateDXGIFactory(&IID_IDXGIFactory, (void **)&factory));
    IDXGIAdapter *adapter;
    for (UINT n = 0; ; ++n) {
        CHECK(IDXGIFactory_EnumAdapters(factory, n, &adapter));
        DXGI_ADAPTER_DESC desc;
        CHECK(IDXGIAdapter_GetDesc(adapter, &desc));
        if ((desc.VendorId == 0x106b && !desc.DeviceId && wcsstr(desc.Description, L"Intel")) ||
            (desc.VendorId == 0x8086 && desc.DeviceId == 0xa780)) {
            printf("adapter=%04x:%04x name=%ls\n", desc.VendorId, desc.DeviceId, desc.Description);
            break;
        }
        IDXGIAdapter_Release(adapter);
    }

    WNDCLASSW wc = {0};
    wc.lpfnWndProc = DefWindowProcW;
    wc.hInstance = GetModuleHandleW(NULL);
    wc.lpszClassName = L"XePlayWindow";
    if (!RegisterClassW(&wc)) return 1;
    DWORD style = WS_CAPTION | WS_SYSMENU;
    RECT rect = {0, 0, W * SCALE, H * SCALE};
    if (!AdjustWindowRect(&rect, style, FALSE)) return 1;
    HWND window = CreateWindowExW(0, wc.lpszClassName, L"XePlay Direct", style,
        CW_USEDEFAULT, CW_USEDEFAULT, rect.right - rect.left, rect.bottom - rect.top,
        NULL, NULL, wc.hInstance, NULL);
    if (!window) return 1;
    ShowWindow(window, SW_SHOWNORMAL);
    UpdateWindow(window);
    int visible = !!IsWindowVisible(window);
    printf("window_visible=%d\n", visible);
    if (!visible) return 1;

    ID3D11Device *device;
    ID3D11DeviceContext *ctx;
    CHECK(D3D11CreateDevice(adapter, D3D_DRIVER_TYPE_UNKNOWN, NULL, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
        NULL, 0, D3D11_SDK_VERSION, &device, NULL, &ctx));
    DXGI_SWAP_CHAIN_DESC swap = {0};
    swap.BufferDesc.Width = W * SCALE;
    swap.BufferDesc.Height = H * SCALE;
    swap.BufferDesc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    swap.SampleDesc.Count = 1;
    swap.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    swap.BufferCount = 2;
    swap.OutputWindow = window;
    swap.Windowed = TRUE;
    swap.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
    IDXGISwapChain *chain;
    CHECK(IDXGIFactory_CreateSwapChain(factory, (IUnknown *)device, &swap, &chain));
    ID3D11Texture2D *back, *staging, *texture;
    CHECK(IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&back));
    ID3D11RenderTargetView *target;
    CHECK(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)back, NULL, &target));
    D3D11_TEXTURE2D_DESC td = {W * SCALE, H * SCALE, 1, 1, swap.BufferDesc.Format,
        {1, 0}, D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ, 0};
    CHECK(ID3D11Device_CreateTexture2D(device, &td, NULL, &staging));

    for (int y = 0; y < H; ++y)
        for (int x = 0; x < W; ++x)
            pixels[y][x] = landscape(x, y);
    D3D11_SUBRESOURCE_DATA data = {pixels, sizeof(pixels[0]), 0};
    td.Width = W;
    td.Height = H;
    td.Usage = D3D11_USAGE_DEFAULT;
    td.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    td.CPUAccessFlags = 0;
    CHECK(ID3D11Device_CreateTexture2D(device, &td, &data, &texture));
    ID3D11ShaderResourceView *view;
    CHECK(ID3D11Device_CreateShaderResourceView(device, (ID3D11Resource *)texture, NULL, &view));
    D3D11_SAMPLER_DESC sd = {0};
    sd.Filter = D3D11_FILTER_MIN_MAG_MIP_POINT;
    sd.AddressU = sd.AddressV = sd.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
    sd.ComparisonFunc = D3D11_COMPARISON_NEVER;
    sd.MaxAnisotropy = 1;
    sd.MaxLOD = D3D11_FLOAT32_MAX;
    ID3D11SamplerState *sampler;
    CHECK(ID3D11Device_CreateSamplerState(device, &sd, &sampler));

    ID3DBlob *vsCode, *psCode;
    CHECK(D3DCompile(shader, sizeof(shader)-1, NULL, NULL, NULL, "vs", "vs_5_0", 0, 0, &vsCode, NULL));
    CHECK(D3DCompile(shader, sizeof(shader)-1, NULL, NULL, NULL, "ps", "ps_5_0", 0, 0, &psCode, NULL));
    ID3D11VertexShader *vs;
    ID3D11PixelShader *ps;
    CHECK(ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(vsCode),
        ID3D10Blob_GetBufferSize(vsCode), NULL, &vs));
    CHECK(ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(psCode),
        ID3D10Blob_GetBufferSize(psCode), NULL, &ps));
    D3D11_VIEWPORT vp = {0, 0, W * SCALE, H * SCALE, 0, 1};
    ID3D11DeviceContext_RSSetViewports(ctx, 1, &vp);
    ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &target, NULL);
    ID3D11DeviceContext_IASetPrimitiveTopology(ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(ctx, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(ctx, ps, NULL, 0);
    ID3D11DeviceContext_PSSetShaderResources(ctx, 0, 1, &view);
    ID3D11DeviceContext_PSSetSamplers(ctx, 0, 1, &sampler);
    ID3D11DeviceContext_Draw(ctx, 3, 0);
    ID3D11DeviceContext_ClearState(ctx);
    ID3D11DeviceContext_CopyResource(ctx, (ID3D11Resource *)staging, (ID3D11Resource *)back);
    D3D11_MAPPED_SUBRESOURCE map;
    CHECK(ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &map));
    // Save only this test's own backbuffer in top-down BGRA order.
    FILE *out = fopen("sunset.bmp", "wbx");
    if (!out) { perror("Create new sunset.bmp"); return 5; }
    BITMAPINFOHEADER info = {0};
    info.biSize = sizeof(info);
    info.biWidth = W * SCALE;
    info.biHeight = -H * SCALE;
    info.biPlanes = 1;
    info.biBitCount = 32;
    info.biSizeImage = W * H * SCALE * SCALE * 4;
    BITMAPFILEHEADER header = {0};
    header.bfType = 0x4d42;
    header.bfOffBits = sizeof(header) + sizeof(info);
    header.bfSize = header.bfOffBits + info.biSizeImage;
    if (fwrite(&header, sizeof(header), 1, out) != 1 ||
        fwrite(&info, sizeof(info), 1, out) != 1) return 5;
    unsigned wrong = 0, black = 0;
    for (int y = 0; y < H * SCALE; ++y) {
        const UINT *row = (const UINT *)((const BYTE *)map.pData + y * map.RowPitch);
        if (fwrite(row, sizeof(*row), W * SCALE, out) != W * SCALE) return 5;
        for (int x = 0; x < W * SCALE; ++x) {
            wrong += row[x] != pixels[y / SCALE][x / SCALE];
            black += (row[x] & 0xffffffu) == 0;
        }
    }
    ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)staging, 0);
    if (fclose(out)) return 5;
    printf("pixels=%u wrong=%u black=%u\n", W * H * SCALE * SCALE, wrong, black);
    HRESULT present = IDXGISwapChain_Present(chain, 1, 0);
    printf("present=%08lx\n", (unsigned long)present);
    for (int tick = 0; tick < 100 && IsWindow(window); ++tick) {
        MSG msg;
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE))
            DispatchMessageW(&msg);
        Sleep(10);
    }
    ID3D11PixelShader_Release(ps);
    ID3D11VertexShader_Release(vs);
    ID3D10Blob_Release(psCode);
    ID3D10Blob_Release(vsCode);
    ID3D11SamplerState_Release(sampler);
    ID3D11ShaderResourceView_Release(view);
    ID3D11Texture2D_Release(texture);
    ID3D11Texture2D_Release(staging);
    ID3D11RenderTargetView_Release(target);
    ID3D11Texture2D_Release(back);
    IDXGISwapChain_Release(chain);
    ID3D11DeviceContext_Release(ctx);
    ID3D11Device_Release(device);
    IDXGIAdapter_Release(adapter);
    IDXGIFactory_Release(factory);
    if (IsWindow(window)) DestroyWindow(window);
    return present != S_OK ? 3 : wrong != 0 ? 4 : 0;
}
