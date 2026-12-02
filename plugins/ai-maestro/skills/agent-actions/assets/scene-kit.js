// Stage(canvas, {fallback, update(dt,t,reduced), draw() custom render, still:true = no animation loop}) -> {ok, reduced, scene, cam, renderer, draw()}
// Shared rules for every 3D page: WebGL check with fallback, 30 fps cap, pause when hidden, still frame when reduced motion.
window.Stage=function(canvas,opt){
  opt=opt||{};const reduced=matchMedia('(prefers-reduced-motion: reduce)').matches;
  let r;try{r=new THREE.WebGLRenderer({canvas,antialias:true,alpha:true});}catch(e){}
  if(!r||!r.getContext()){canvas.style.display='none';if(opt.fallback)opt.fallback.style.display='block';
    try{maestro.send('custom','webgl',{ok:false})}catch(e){}return{ok:false,reduced};}
  const scene=new THREE.Scene(),cam=new THREE.PerspectiveCamera(45,2,.1,100);cam.position.set(0,0,9);
  scene.add(new THREE.AmbientLight(0xffffff,.6));const L=new THREE.DirectionalLight(0xffffff,1.1);L.position.set(3,5,6);scene.add(L);
  const draw=()=>opt.draw?opt.draw():r.render(scene,cam);
  function size(){const w=canvas.clientWidth,h=canvas.clientHeight;r.setPixelRatio(Math.min(devicePixelRatio,2));r.setSize(w,h,false);cam.aspect=w/h;cam.updateProjectionMatrix();draw();}
  addEventListener('resize',size);size();
  let last=0,run=true,raf=0;const animate=!reduced&&!opt.still;
  function loop(t){if(!run)return;raf=requestAnimationFrame(loop);if(t-last<33)return;const dt=Math.min((t-last)/1000,.1);last=t;
    if(opt.update)opt.update(dt,t/1000,reduced);draw();}
  document.addEventListener('visibilitychange',()=>{run=!document.hidden;if(run&&animate){cancelAnimationFrame(raf);raf=requestAnimationFrame(loop);}});
  if(animate)raf=requestAnimationFrame(loop);
  return{ok:true,reduced,scene,cam,renderer:r,draw};
};
