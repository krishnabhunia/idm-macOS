const {test} = require('node:test')
const assert = require('node:assert/strict')
const {attachIDM, safeURL} = require('../Extension/background.js')
const {installSafariLinks} = require('../Extension/safari-links.js')

const url = 'https://files.example.org/archive.zip'
const file = (id, patch={}) => ({
    id, url, incognito: false, canResume: false, state: 'in_progress', danger: 'safe',
    filename: '/Users/sample/Downloads/archive.zip', totalBytes: 1000000, ...patch
})

function fixtures(name, result = false, setup) {
    const events = []
    const messages = []
    function event() {
        let listener
        return {addListener(fn) { listener = fn }, fire(...args) { return listener(...args) }}
    }
    function receive(payload) {
        messages.push(payload)
        if (result === 'unavailable') throw Error('not installed')
        return {accepted: result}
    }
    const api = {
        action: {onClicked:event(), setBadgeText:({text})=>events.push('badge '+text)},
        runtime: {
            id:'extension-id',
            onMessage:event(),
            connectNative() {
                const onMessage = event(), onDisconnect = event()
                return {
                    onMessage, onDisconnect, disconnect:()=>onDisconnect.fire(),
                    postMessage(payload) {
                        if (result === 'disconnect') onDisconnect.fire()
                        else onMessage.fire(receive(payload))
                    }
                }
            },
            sendNativeMessage: (_,payload)=>receive(payload)
        },
        downloads: {
            onCreated: event(),
            async pause(id) {
                events.push('pause '+id)
                if (result === 'finished') throw Error('already finished')
            },
            search:({id})=>[file(id,{paused:true, canResume:result!=='cannot resume'})],
            async resume(id) { events.push('resume '+id) },
            async cancel(id) { events.push('cancel '+id) }
        }
    }
    setup?.(api, event)
    attachIDM(api,name)
    return {api,events,messages}
}

for (const name of ['Chrome','Edge','Firefox']) {
    test(name+' rejects only one request and does not skip a subsequent identical URL',async()=>{
        const {api,events,messages} = fixtures(name)
        for (const id of [1,2]) await api.downloads.onCreated.fire(file(id))
        assert.deepEqual(events,['pause 1','resume 1','pause 2','resume 2'])
        assert.equal(messages.length,2)
        assert.deepEqual(messages[0],{browser:name,action:'download',files:[{url,filename:'archive.zip',size:1000000}]})
    })
    test(name+' cancels the original only upon acceptance',async()=>{
        const {api,events,messages} = fixtures(name,true)
        await Promise.all([api.downloads.onCreated.fire(file(1)),api.downloads.onCreated.fire(file(1))])
        assert.deepEqual(events,['pause 1','cancel 1'])
        assert.equal(messages.length,1)
    })
}

test('native host failure or non-resumable item leaves the browser in charge',async()=>{
    for (const result of ['unavailable','disconnect','cannot resume','finished']) {
        const {api,events,messages} = fixtures('Chrome',result)
        await api.downloads.onCreated.fire(file(10))
        assert.deepEqual(events,result==='finished'?['pause 10']:['pause 10','resume 10'])
        if(result==='cannot resume') assert.equal(messages.length,0)
    }
})

test('private, paused, unsafe and non-HTTP transfers remain in the browser',async()=>{
    const {api,events} = fixtures('Chrome',true)
    for (const options of [
        {url:'blob:https://example.org/1'}, {url:'file:///tmp/a'}, {incognito:true},
        {url:'https://guest:pass@example.org/x'}, {url:url+'?password=bad'},
        {url:url+'?access_token=bad'}, {url:url+'?token=bad'}, {danger:'dangerous'}, {paused:true},
        {byExtensionId:'another-extension'}, {state:'complete'}
    ]) await api.downloads.onCreated.fire(file(1,options))
    assert.deepEqual(events,[])
    assert.equal(safeURL(url+'#anchor'),url)
})

test('Safari direct links replay once on decline or disconnect, never on approval',async()=>{
    for (const decision of [true,false,'unavailable']) {
        const {api,messages} = fixtures('Safari',decision)
        let listener, fallbacks = 0, prevented = 0
        const doc = {addEventListener:(_,fn)=>listener=fn,baseURI:url,
            documentElement:{appendChild(){}},
            createElement:()=>({remove(){},click(){fallbacks++; listener({...event,isTrusted:false})}})
        }
        api.runtime.sendMessage = msg=>new Promise(resolve=>{
            api.runtime.onMessage.fire(msg,{id:api.runtime.id,tab:{incognito:false}},resolve)
        })
        installSafariLinks(doc,api)
        const link = {
            href:url, download:'archive.zip', hasAttribute:()=>false
        }
        const event = {isTrusted:true,button:0,target:{closest:()=>link},preventDefault:()=>prevented++}
        await listener({...event,metaKey:true})
        await listener({...event,defaultPrevented:true})
        await listener(event)
        await listener(event)
        assert.equal(prevented,2)
        assert.equal(messages.length,2)
        assert.equal(fallbacks,decision===true?0:2)
    }
})

test('Media found reads direct sources on request only and filters credentials and duplicates',async()=>{
    const {api,messages,events} = fixtures('Firefox',true)
    const sample = {currentSrc:'https://media.example.org/clip.mp4',videoHeight:1080,querySelectorAll:()=>[]}
    const old = global.document
    try {
        global.document={querySelectorAll:()=>[sample,sample,
            {...sample,currentSrc:'blob:https://media.example.org/1'},
            {...sample,currentSrc:'https://media.example.org/live.m3u8'},
            {...sample,currentSrc:'https://media.example.org/keyed.mp4',mediaKeys:{}},
            {...sample,currentSrc:'https://guest:pass@media.example.org/file.mp3'}]}
        api.scripting={executeScript:({func})=>[{result:func()}]}
        await api.action.onClicked.fire({id:5,incognito:true})
        assert.equal(messages.length,0)
        await api.action.onClicked.fire({id:5})
        assert.deepEqual(messages,[{browser:'Firefox',action:'media',files:[{
            url:sample.currentSrc,filename:'clip.mp4',format:'MP4',quality:'1080p'
        }]}])
        assert.deepEqual(events,['badge 1'])
    } finally { global.document=old }
})

test('Safari manual link command honors its setting and falls back in one tab',async()=>{
    for (const choice of [true,false]) {
        let menu, tabs = [], manual = true
        const {api,messages} = fixtures('Safari',choice,(api,event)=>{
            api.contextMenus = {
                async removeAll() { menu = null },
                create(value) { menu = value },
                onClicked:event()
            }
            api.tabs = {create:({url})=>tabs.push(url)}
            api.runtime.onInstalled = event()
            api.storage = {local:{get:async()=>({manual})},onChanged:event()}
        })
        await api.runtime.onInstalled.fire()
        assert.equal(menu.title,'Download with IDM')
        const click = {menuItemId:menu.id,linkUrl:url}
        await api.contextMenus.onClicked.fire(click,{incognito:true})
        await api.contextMenus.onClicked.fire(click,{incognito:false})
        assert.equal(messages.length,1)
        assert.deepEqual(tabs,choice?[]:[url])
        manual = false
        await api.runtime.onInstalled.fire()
        assert.equal(menu,null)
    }
})

test('Safari automatic intercept can be turned off independently', async()=>{
    let listener
    const doc = {addEventListener:(_,fn)=>listener=fn,baseURI:url}
    const api = {storage:{local:{get:async()=>({automatic:false})},onChanged:{addListener(){}}}}
    installSafariLinks(doc,api)
    await Promise.resolve()
    await listener({isTrusted:true,button:0,target:{closest:()=>assert.fail('automatic intercept disabled')}})
})
