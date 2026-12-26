// node bake_taiga.mjs <prepared TreeGen lab> <scratch directory> (from repo root)
import {createRequire} from 'node:module';
import {mkdirSync, readFileSync, writeFileSync} from 'node:fs';
import {resolve} from 'node:path';
const [labPath, workPath] = process.argv.slice(2);
const lab = resolve(labPath), work = resolve(workPath);
const revision = readFileSync(resolve(lab, 'revision.txt'), 'utf8').trim();
if (revision !== '1f01a078431417b9f16c0e23292354a81f133fa9') throw Error('Unexpected TreeGen revision');
const require = createRequire(resolve(lab, 'package.json'));
const {chromium} = require('playwright-core');
const exporter = await require('esbuild').build({
    entryPoints: [resolve(lab, 'source/editor/export.js')],
    bundle: true, format: 'esm', external: ['three'], write: false
});
for (const dir of ['canopy', 'review', 'shrubs', 'tmp']) mkdirSync(resolve(work, dir), {recursive:true});
process.env.TMPDIR = resolve(work, 'tmp');
const browser = await chromium.launch({executablePath: process.env.CHROME_BIN || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'});
try {
    const page = await browser.newPage();
    page.on("requestfailed", request => console.warn(request.url()));
    const imports = {
        three: '/node_modules/three/build/three.module.js',
        'three/src/': '/node_modules/three/src/',
        'three/addons/': '/node_modules/three/examples/jsm/',
        fflate: '/node_modules/fflate/esm/browser.js'
    };
    await page.route('**/*', route => {
        const url = new URL(route.request().url());
        if (url.origin !== 'http://plants.local') return route.abort();
        if (url.pathname === '/source/editor/export.js') {
            return route.fulfill({body: exporter.outputFiles[0].text, contentType: 'application/javascript'});
        }
        if (url.pathname === "/source/docs/phenology/michigan-phenology.json") {
            return route.fulfill({path: resolve(lab, "." + url.pathname), contentType: "application/json"});
        }
        if (url.pathname === '/') return route.fulfill({contentType:'text/html', body:'<script type="importmap">'+JSON.stringify({imports})+'</script>'});
        if (!/^\/(source\/(src|editor)|node_modules\/(three|fflate|@comfyorg\/fbx-exporter-three))\/[\w./-]+\.js$/.test(url.pathname)) return route.abort();
        return route.fulfill({path:resolve(lab, '.'+url.pathname), contentType:'application/javascript'});
    });
    await page.goto('http://plants.local');
    const manifest = JSON.parse(readFileSync('Resources/KareliaTree/manifest.json'));
    // Concentric square rings, from the horizon towards the zenith.
    for (const frame of manifest.frames) {
        const a = frame.col - 3.5, b = frame.row - 3.5;
        const ring = 3.5 - Math.max(Math.abs(a), Math.abs(b));
        const elevation = [0, 20, 50, 80][ring] * Math.PI / 180;
        const horizontal = Math.cos(elevation) / Math.hypot(a + b, a - b);
        frame.direction = [(a + b) * horizontal, (a - b) * horizontal, Math.sin(elevation)];
        frame.rootUV = [0.5, 0.5 - manifest.centerHeight / manifest.orthoScale * Math.cos(elevation)];
    }
    writeFileSync(resolve(work, 'taiga-views.json'), JSON.stringify(manifest));
    const plants = [['pine','Scots Pine',317], ['spruce','Norway Spruce',318], ['birch','Downy Birch',319],
                    ['heather','Common Heather',320], ['dwarf-birch','Dwarf Birch',321]];
    for (const [key,species,seed] of plants) {
        const files = await page.evaluate(async ({key,species,seed,manifest}) => {
            const T = await import('three');
            const {createTree,createMeshLOD,planTreeLODs} = await import('/source/src/index.js');
            const tree = createTree({species,seed});
            const renderer = new T.WebGLRenderer({alpha:true,antialias:true,preserveDrawingBuffer:true});
            const scene = new T.Scene(), sun = new T.DirectionalLight(0xfff2d9,3.48);
            sun.position.set(-84,100,37);
            scene.add(tree,sun,new T.HemisphereLight(0xe0ebff,0x99a6ad,1.06));
            const camera = new T.OrthographicCamera(-1,1,1,-1,.01,240);
            const files = {};
            function render(size, center, half, direction) {
                camera.left=camera.bottom=-half; camera.right=camera.top=half;
                camera.position.copy(center).addScaledVector(new T.Vector3(...direction).normalize(),60);
                camera.lookAt(center); camera.updateProjectionMatrix();
                renderer.setSize(size,size); renderer.render(scene,camera);
                return renderer.domElement;
            }
            const height = tree.bounds.max.y-tree.bounds.min.y;
            if (key === 'heather' || key === 'dwarf-birch') {
                const center=tree.bounds.getCenter(new T.Vector3());
                const half=tree.bounds.getSize(new T.Vector3()).length()/2;
                for (const [view,direction] of [['side',[0,0,1]],['top',[0,1,.00001]]]) {
                    files['shrubs/'+key+'-'+view+'.png']=render(512,center,half,direction).toDataURL().split(',')[1];
                }
            } else {
                const center=new T.Vector3(0,tree.bounds.min.y+height/2,0);
                const half=height*manifest.orthoScale/(4*manifest.centerHeight);
                const atlas=document.createElement('canvas');
                atlas.width=atlas.height=1024;
                const context=atlas.getContext('2d');
                for (const {row,col,direction:[x,y,z]} of manifest.frames)
                    context.drawImage(render(128,center,half,[x,z,-y]),col*128,(7-row)*128);
                files['canopy/'+key+'-canopy.png']=atlas.toDataURL().split(',')[1];
                const {glb}=await import('/source/editor/export.js');
                const lod=createMeshLOD(tree,planTreeLODs(tree,{profile:'mobile'}).levels[0].factor);
                const bytes=await glb(lod);
                files['review/'+key+'-mobile.glb']=await new Promise(done=>{
                    const reader=new FileReader(); reader.onload=()=>done(reader.result.split(',')[1]);
                    reader.readAsDataURL(new Blob([bytes]));
                });
                lod.dispose();
            }
            tree.dispose(); renderer.dispose();
            return files;
        }, {key,species,seed,manifest});
        for (const [path,data] of Object.entries(files)) writeFileSync(resolve(work,path),Buffer.from(data,'base64'));
    }
} finally { await browser.close(); }
