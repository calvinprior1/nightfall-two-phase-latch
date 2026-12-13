import asyncio, base64, os, sys
from playwright.async_api import async_playwright
OUT = '/home/claude/work/retro/src_glb'
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox','--use-angle=swiftshader','--enable-unsafe-swiftshader','--ignore-gpu-blocklist'])
        pg = await b.new_page(viewport={'width': 800, 'height': 500})
        logs = []
        pg.on('console', lambda m: logs.append(m.type + ': ' + m.text) if m.type in ('error',) else None)
        pg.on('pageerror', lambda e: logs.append('PAGEERROR: ' + str(e)))
        await pg.goto('http://127.0.0.1:8765/export_v.html')
        await pg.wait_for_function('window.__ready===true', timeout=180000)
        if 'shots' in sys.argv:
            for n in ('silver', 'wood', 'portable'):
                url = await pg.evaluate(f'window.shotVariant("{n}", 0.55)')
                open(f'/home/claude/work/retro/var_test/tv_{n}.jpg', 'wb').write(base64.b64decode(url.split(',')[1]))
        else:
            res = await pg.evaluate('window.exportVariants()')
            for k in ('silver', 'wood', 'portable'):
                open(f'{OUT}/tv_{k}.glb', 'wb').write(base64.b64decode(res[k]))
            open(f'{OUT}/tv_variants_meta.json', 'w').write(res['meta'])
        for l in logs[:20]: print(l)
        await b.close()
asyncio.run(main())
