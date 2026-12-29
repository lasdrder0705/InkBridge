/*!
 * DSH Go 9a2c6fe1, app/lib/themes/accent.dart, AppAccent.presets
 * © 2026 CikeSeven (MIT, see COMPOSER_LICENSE).
 * app/lib/state/settings_state.dart / ChatTextSize, AGPL-3.0, see LICENSE.
 * Converted to pairs of CSS color tables for InkBridge, 2026-12-26.
 */
export const themes={system:'跟随系统',light:'浅色',dark:'深色'};
export const textSize={base:16,min:8,max:32};
export const accents={
  mist:{name:'雾蓝',
    light:{accent:'#4B67B4','on-accent':'#FFFFFF',container:'#DEE8FF',bubble:'#D9E4FD',glow:'#ABC3FC',haze:'#D5CBEB'},
    dark:{accent:'#97B1F0','on-accent':'#121C34',container:'#2E3C5F',bubble:'#293144',glow:'#51679D',haze:'#514765'}},
  daiqing:{name:'黛青',
    light:{accent:'#236185','on-accent':'#FFFFFF',container:'#DBEAF5',bubble:'#D6E7F3',glow:'#A2CAE5',haze:'#C7D0EC'},
    dark:{accent:'#8CB9D7','on-accent':'#0D1F2B',container:'#274152',bubble:'#26333C',glow:'#466E88',haze:'#444C66'}},
  dusk:{name:'暮紫',
    light:{accent:'#726291','on-accent':'#FFFFFF',container:'#EAE5F4',bubble:'#E6E1F1',glow:'#C8BDE1',haze:'#E6C7D7'},
    dark:{accent:'#B8ABD2','on-accent':'#1F1A29',container:'#40394F',bubble:'#332F3B',glow:'#6D6284',haze:'#5F4353'}},
  turquoise:{name:'松石',
    light:{accent:'#34766F','on-accent':'#FFFFFF',container:'#DBECE9',bubble:'#D6E8E6',glow:'#A3CEC8',haze:'#B9D7E3'},
    dark:{accent:'#8DBEB7','on-accent':'#0D211F',container:'#274340',bubble:'#263533',glow:'#47726D',haze:'#34525E'}},
  amber:{name:'琥珀',
    light:{accent:'#8D6636','on-accent':'#FFFFFF',container:'#F2E6D9',bubble:'#EEE2D3',glow:'#DCBE9D',haze:'#EAC8C1'},
    dark:{accent:'#CCAC87','on-accent':'#271A0C',container:'#4C3A25',bubble:'#392F24',glow:'#7F6343',haze:'#64443D'}},
  graphite:{name:'石墨',
    light:{accent:'#2C2E32','on-accent':'#FFFFFF',container:'#E3E6EC',bubble:'#E0E3E8',glow:'#BBBEC3',haze:'#CED1D6'},
    dark:{accent:'#E5E8ED','on-accent':'#191B1E',container:'#3B3D41',bubble:'#2E3034',glow:'#616368',haze:'#4A4D52'}},
};

export function visualPreferences(h){
  return {
    theme:typeof h.theme==='string'&&Object.hasOwn(themes,h.theme)?h.theme:'system',
    accent:typeof h.accent==='string'&&Object.hasOwn(accents,h.accent)?h.accent:'mist',
    textSize:Number.isFinite(h.textSize)&&h.textSize>=textSize.min&&h.textSize<=textSize.max?h.textSize:textSize.base,
    density:h.density==='compact'?'compact':'normal',
    enterSends:h.enterSends!==false,
    starters:h.starters!==false,
    showUsage:h.showUsage!==false
  };
}

let systemDark,selected;
function paint(){
  const root=document.documentElement;
  const mode=selected.theme==='system'?(systemDark.matches?'dark':'light'):selected.theme;
  Object.assign(root.dataset,{theme:mode,density:selected.density,
    starters:String(selected.starters),usage:String(selected.showUsage)});
  for(const [name,color] of Object.entries(accents[selected.accent][mode]))root.style.setProperty('--dsh-'+name,color);
  root.style.setProperty('--dsh-font-size',selected.textSize+'px');
}
export function applyAppearance(h){
  selected=visualPreferences(h);
  if(!systemDark){
    systemDark=matchMedia('(prefers-color-scheme: dark)');
    systemDark.addEventListener('change',paint);
  }
  paint();
}

// Count records in this branch only, not a provider's account balance. Older
// books store the same metrics as a short, fixed-format label.
export function usageStats(chats){
  const totals={turns:0,steps:0,tools:0,input:0,output:0,cacheRead:0,cacheWrite:0,cacheHitRate:null,reported:0};
  for(const chat of chats)for(const m of chat.items){
    if(m.role!=='assistant'||m.demo)continue;
    const match=m.usage?.match(/^(\d+) 轮 · (\d+) 次工具调用(?: · (\d+) 输入 \/ (\d+|–) 输出 tokens)?/);
    const data=m.metrics||(match&&{steps:+match[1],tools:+match[2],input:+match[3],output:+match[4]});
    if(!data)continue;
    totals.turns++;
    for(const key of ['steps','tools','input','output','cacheRead','cacheWrite']){
      if(Number.isSafeInteger(data[key])&&data[key]>=0)totals[key]+=data[key];
    }
    if(Number.isSafeInteger(data.input)&&Number.isSafeInteger(data.output))totals.reported++;
  }
  if(totals.input>0&&totals.cacheRead>0){
    totals.cacheHitRate=Math.min(100,Math.round(totals.cacheRead*100/totals.input));
  }
  return totals;
}
