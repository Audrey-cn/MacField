// SPDX-License-Identifier: MIT
// Eight offscreen frames. Run in a new folder with XePlay Direct.
#define COBJMACROS
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <string.h>
#define CHECK(x) do { HRESULT hr=(x); if(FAILED(hr)){fprintf(stderr,"%s: %08lx\n",#x,hr);return 2;} }while(0)
static const char source[] =
"cbuffer Tick : register(b0) { float4 tick; };"
"float4 vs(uint i:SV_VertexID):SV_Position {"
"return float4(i==2?3:-1,i==1?3:-1,0,1);}"
"float4 ps(float4 p:SV_Position):SV_Target {"
"float2 q=p.xy; float t=tick.x;"
"if(abs(q.x-40-t*4)<20 && abs(q.y-81)<3)return float4(0,1,0,1);"
"float2 b=q-float2(24+t*5,62-t*3);"
"if(dot(b,b)<16)return float4(1,1,1,1);"
"if(q.y<28 && frac(q.x/16)<0.875 && frac(q.y/10)<0.8)return float4(1,0,0,1);"
"return float4(0,0,0,1);}";

// Two 16-byte records, same field order as MTLDrawPrimitivesIndirectArguments.
// Record zero is a no-op so ignoring the byte offset loses the board.
static const char generate[] =
"cbuffer Tick : register(b0) { float4 tick; };"
"RWBuffer<uint> args : register(u0);"
"[numthreads(1,1,1)] void cs() {"
"uint frame=(uint)tick.x;"
"args[0]=0;args[1]=1;args[2]=0;args[3]=frame;"
"args[4]=(frame&3)==1?0:3;args[5]=(frame&3)==3?0:1;"
"args[6]=0;args[7]=0;}";
static const char marker[] =
"float4 ps():SV_Target { return float4(0,1,1,1); }";

int main(int argc,char**argv) {
    int indirect=argc==1 || (argc==3 && !strcmp(argv[2],"--indirect"));
    if(argc!=2 && !indirect)return 1;
    setbuf(stdout,NULL);
    IDXGIFactory *factory=NULL;
    CHECK(CreateDXGIFactory(&IID_IDXGIFactory,(void**)&factory));
    IDXGIAdapter *adapter=NULL;
    for(UINT n=0;;n++){
        CHECK(IDXGIFactory_EnumAdapters(factory,n,&adapter));
        DXGI_ADAPTER_DESC a;
        CHECK(IDXGIAdapter_GetDesc(adapter,&a));
        printf("adapter=%04x:%04x name=%ls\n",a.VendorId,a.DeviceId,a.Description);
        // DXMT 0.81 reports 106b:0000 by default regardless of hardware.
        if(a.VendorId==0x106b && a.DeviceId==0 && wcsstr(a.Description,L"Intel"))break;
        if(a.VendorId==0x8086 && a.DeviceId==0xa780)break;
        IDXGIAdapter_Release(adapter);
    }
    ID3D11Device *d=NULL;
    ID3D11DeviceContext *ctx=NULL;
    D3D_FEATURE_LEVEL level;
    CHECK(D3D11CreateDevice(adapter,D3D_DRIVER_TYPE_UNKNOWN,NULL,0,NULL,0,D3D11_SDK_VERSION,&d,&level,&ctx));
    printf("level=%x\n",level);
    ID3DBlob *v=NULL,*p=NULL;
    CHECK(D3DCompile(source,sizeof(source)-1,NULL,NULL,NULL,"vs","vs_5_0",0,0,&v,NULL));
    CHECK(D3DCompile(source,sizeof(source)-1,NULL,NULL,NULL,"ps","ps_5_0",0,0,&p,NULL));
    ID3D11VertexShader *vs=NULL;
    ID3D11PixelShader *ps=NULL;
    CHECK(ID3D11Device_CreateVertexShader(d,ID3D10Blob_GetBufferPointer(v),ID3D10Blob_GetBufferSize(v),NULL,&vs));
    CHECK(ID3D11Device_CreatePixelShader(d,ID3D10Blob_GetBufferPointer(p),ID3D10Blob_GetBufferSize(p),NULL,&ps));
    D3D11_TEXTURE2D_DESC td={128,96,1,1,DXGI_FORMAT_R8G8B8A8_UNORM,{1,0},D3D11_USAGE_DEFAULT,D3D11_BIND_RENDER_TARGET,0,0};
    ID3D11Texture2D *render=NULL,*staging=NULL;
    CHECK(ID3D11Device_CreateTexture2D(d,&td,NULL,&render));
    td.Usage=D3D11_USAGE_STAGING;td.BindFlags=0;td.CPUAccessFlags=D3D11_CPU_ACCESS_READ;
    CHECK(ID3D11Device_CreateTexture2D(d,&td,NULL,&staging));
    ID3D11RenderTargetView *view=NULL;
    CHECK(ID3D11Device_CreateRenderTargetView(d,(ID3D11Resource*)render,NULL,&view));
    D3D11_BUFFER_DESC bd={16,D3D11_USAGE_DEFAULT,D3D11_BIND_CONSTANT_BUFFER,0,0,0};
    ID3D11Buffer *buf=NULL;
    CHECK(ID3D11Device_CreateBuffer(d,&bd,NULL,&buf));
    ID3D11ComputeShader *cs=NULL;
    ID3D11PixelShader *stripe=NULL;
    ID3D11Buffer *args=NULL,*readback=NULL;
    ID3D11UnorderedAccessView *uav=NULL;
    if(indirect){
        ID3DBlob *code=NULL,*log=NULL;
        HRESULT result=D3DCompile(generate,sizeof(generate)-1,NULL,NULL,NULL,"cs","cs_5_0",0,0,&code,&log);
        if(log){
            fwrite(ID3D10Blob_GetBufferPointer(log),1,ID3D10Blob_GetBufferSize(log),stderr);
            ID3D10Blob_Release(log);
        }
        CHECK(result);
        CHECK(ID3D11Device_CreateComputeShader(d,ID3D10Blob_GetBufferPointer(code),ID3D10Blob_GetBufferSize(code),NULL,&cs));
        ID3D10Blob_Release(code);
        CHECK(D3DCompile(marker,sizeof(marker)-1,NULL,NULL,NULL,"ps","ps_5_0",0,0,&code,NULL));
        CHECK(ID3D11Device_CreatePixelShader(d,ID3D10Blob_GetBufferPointer(code),ID3D10Blob_GetBufferSize(code),NULL,&stripe));
        ID3D10Blob_Release(code);
        D3D11_BUFFER_DESC ab={32,D3D11_USAGE_DEFAULT,D3D11_BIND_UNORDERED_ACCESS,0,D3D11_RESOURCE_MISC_DRAWINDIRECT_ARGS,0};
        CHECK(ID3D11Device_CreateBuffer(d,&ab,NULL,&args));
        D3D11_UNORDERED_ACCESS_VIEW_DESC ud={0};
        ud.Format=DXGI_FORMAT_R32_UINT;
        ud.ViewDimension=D3D11_UAV_DIMENSION_BUFFER;
        ud.Buffer.NumElements=8;
        CHECK(ID3D11Device_CreateUnorderedAccessView(d,(ID3D11Resource*)args,&ud,&uav));
        D3D11_BUFFER_DESC rb={32,D3D11_USAGE_STAGING,0,D3D11_CPU_ACCESS_READ,0,0};
        CHECK(ID3D11Device_CreateBuffer(d,&rb,NULL,&readback));
        ID3D11DeviceContext_CSSetShader(ctx,cs,NULL,0);
        ID3D11DeviceContext_CSSetConstantBuffers(ctx,0,1,&buf);
    }
    D3D11_VIEWPORT vp={0,0,128,96,0,1};
    ID3D11DeviceContext_RSSetViewports(ctx,1,&vp);
    ID3D11DeviceContext_OMSetRenderTargets(ctx,1,&view,NULL);
    ID3D11DeviceContext_IASetPrimitiveTopology(ctx,D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(ctx,vs,NULL,0);
    ID3D11DeviceContext_PSSetShader(ctx,ps,NULL,0);
    ID3D11DeviceContext_PSSetConstantBuffers(ctx,0,1,&buf);
    const char *output = argc == 1 ? "board.rgba" : argv[1];
    FILE *out=fopen(output,"wbx");
    if(!out){perror("Create new board output");return 3;}
    LARGE_INTEGER freq,start,end;QueryPerformanceFrequency(&freq);
    for(int i=0;i<8;i++){
        if(i==4)Sleep(100);
        QueryPerformanceCounter(&start);
        float tick[4]={(float)i};
        ID3D11DeviceContext_UpdateSubresource(ctx,(ID3D11Resource*)buf,0,NULL,tick,0,0);
        if(indirect){
            const float blue[4]={0,0,1,1};
            ID3D11DeviceContext_ClearRenderTargetView(ctx,view,blue);
            ID3D11UnorderedAccessView *none=NULL;
            ID3D11DeviceContext_CSSetUnorderedAccessViews(ctx,0,1,&uav,NULL);
            ID3D11DeviceContext_Dispatch(ctx,1,1,1);
            ID3D11DeviceContext_CSSetUnorderedAccessViews(ctx,0,1,&none,NULL);
            ID3D11DeviceContext_RSSetViewports(ctx,1,&vp);
            ID3D11DeviceContext_PSSetShader(ctx,ps,NULL,0);
            ID3D11DeviceContext_DrawInstancedIndirect(ctx,args,16);
            D3D11_VIEWPORT edge={112,0,16,96,0,1};
            ID3D11DeviceContext_RSSetViewports(ctx,1,&edge);
            ID3D11DeviceContext_PSSetShader(ctx,stripe,NULL,0);
        }
        ID3D11DeviceContext_Draw(ctx,3,0);
        if(indirect)ID3D11DeviceContext_CopyResource(ctx,(ID3D11Resource*)readback,(ID3D11Resource*)args);
        ID3D11DeviceContext_CopyResource(ctx,(ID3D11Resource*)staging,(ID3D11Resource*)render);
        D3D11_MAPPED_SUBRESOURCE map;
        CHECK(ID3D11DeviceContext_Map(ctx,(ID3D11Resource*)staging,0,D3D11_MAP_READ,0,&map));
        QueryPerformanceCounter(&end);
        unsigned errors=0;
        for(int y=0;y<96;y++){
            UINT *row=(UINT*)((BYTE*)map.pData+y*map.RowPitch);
            for(int x=0;x<128;x++){
                int dx=2*(x-24-i*5)+1,dy=2*(y-62+i*3)+1;
                UINT expected=(y>=78&&y<84&&x>=20+i*4&&x<60+i*4)?0xff00ff00u:
                    dx*dx+dy*dy<64?0xffffffffu:y<28&&x%16<14&&y%10<8?0xff0000ffu:0xff000000u;
                if(indirect && (i&1))expected=0xffff0000u;
                if(indirect && x>=112)expected=0xffffff00u;
                errors+=row[x]!=expected;
            }
            if(fwrite(row,4,128,out)!=128)return 4;
        }
        ID3D11DeviceContext_Unmap(ctx,(ID3D11Resource*)staging,0);
        if(indirect){
            const UINT expected[]={0,1,0,(UINT)i,i%4==1?0u:3u,i%4==3?0u:1u,0,0};
            CHECK(ID3D11DeviceContext_Map(ctx,(ID3D11Resource*)readback,0,D3D11_MAP_READ,0,&map));
            const UINT *words=map.pData;
            int match=!memcmp(words,expected,sizeof(expected));
            printf("indirect=%d guard=%u,%u,%u,%u args=%u,%u,%u,%u match=%d\n",
                   i,words[0],words[1],words[2],words[3],words[4],words[5],words[6],words[7],match);
            ID3D11DeviceContext_Unmap(ctx,(ID3D11Resource*)readback,0);
            if(!match)return 6;
        }
        printf("frame=%d readback_us=%lld wrong=%u\n",i,(end.QuadPart-start.QuadPart)*1000000/freq.QuadPart,errors);
        if(errors)return 5;
    }
    ID3D11DeviceContext_ClearState(ctx);
    if(indirect){
        ID3D11ComputeShader_Release(cs);ID3D11PixelShader_Release(stripe);
        ID3D11UnorderedAccessView_Release(uav);
        ID3D11Buffer_Release(args);ID3D11Buffer_Release(readback);
    }
    ID3D11Buffer_Release(buf);ID3D11RenderTargetView_Release(view);
    ID3D11Texture2D_Release(render);ID3D11Texture2D_Release(staging);
    ID3D11VertexShader_Release(vs);ID3D11PixelShader_Release(ps);
    ID3D10Blob_Release(v);ID3D10Blob_Release(p);
    ID3D11DeviceContext_Release(ctx);ID3D11Device_Release(d);
    IDXGIAdapter_Release(adapter);IDXGIFactory_Release(factory);
    return fclose(out)!=0;
}
