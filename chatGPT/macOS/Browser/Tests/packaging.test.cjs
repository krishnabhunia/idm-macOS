const {test} = require('node:test')
const path = require('node:path')
const fs = require('node:fs')
const {execFileSync} = require('node:child_process')
const assert = require('node:assert/strict')
const os = require('node:os')
const vm = require('node:vm')
const root = path.resolve(__dirname,'..')
const extensionID = 'abcdefghijklmnop'.repeat(2)

test('generated MV3 packages are separate and use the intended permissions', t=>{
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(),'idm-extension-'))
    t.after(()=>fs.rmSync(tmp,{recursive:true,force:true}))
    execFileSync(path.join(root,'build.sh'),[tmp])
    for (const name of ['Chrome','Edge','Firefox','Safari']) {
        const dir = path.join(tmp,name)
        const manifest = JSON.parse(fs.readFileSync(path.join(dir,'manifest.json'),'utf8'))
        assert.equal(manifest.manifest_version,3)
        assert.equal(manifest.permissions.includes('downloads'),name!=='Safari')
        assert.equal(Boolean(manifest.content_scripts),name==='Safari')
        assert(manifest.permissions.includes('nativeMessaging'))
        assert(!manifest.permissions.includes('cookies'))
        assert(!manifest.permissions.includes('webRequest'))
        for (const source of fs.readdirSync(dir).filter(f=>f.endsWith('.js'))) {
            new vm.Script(fs.readFileSync(path.join(dir,source),'utf8'))
        }
    }
})

test('native host registration is per-user and scoped to the exact extension ID', t=>{
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(),'idm-host-'))
    t.after(()=>fs.rmSync(tmp,{recursive:true,force:true}))
    const app = path.join(tmp,'Test IDM.app')
    const helper = path.join(app,'Contents/MacOS/IDMBridge')
    fs.mkdirSync(path.dirname(helper),{recursive:true})
    fs.writeFileSync(helper,'',{mode:0o700})
    const install = (...args)=>execFileSync(path.join(root,'install-host.sh'),args,{env:{...process.env,HOME:tmp},stdio:'pipe'})
    for (const [name,subdir] of [['Chrome','Google/Chrome'],['Edge','Microsoft Edge'],['Firefox','Mozilla']]) {
        const manifest = path.join(tmp,'Library/Application Support',subdir,'NativeMessagingHosts/com.krishnabhunia.idm.json')
        if (name==='Firefox') install(name,app)
        else {
            assert.throws(()=>install(name,'*',app))
            install(name,extensionID,app)
        }
        const registration=JSON.parse(fs.readFileSync(manifest,'utf8'))
        assert.equal(registration.path,helper)
        assert.equal(fs.statSync(manifest).mode & 0o777,0o600)
        if (name==='Firefox') assert.deepEqual(registration.allowed_extensions,['idm@krishnabhunia.com'])
        else assert.deepEqual(registration.allowed_origins,['chrome-extension://'+extensionID+'/'])
        install('--remove',name)
        assert(!fs.existsSync(manifest))
    }
})
