/**
 * @description Job diário do expurgo. Chama a implementação por nome para que o job agendado
 *              não bloqueie o deploy das demais classes do app.
 **/
public class PurgeScheduler implements Schedulable {
    public void execute(SchedulableContext context) {
        ((Schedulable) Type.forName('PurgeScheduledRun').newInstance()).execute(context);
    }
}
