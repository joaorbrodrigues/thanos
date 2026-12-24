/**
 * @description Implementação do job diário; instanciada por PurgeScheduler.
 **/
public class PurgeScheduledRun implements Schedulable {
    public void execute(SchedulableContext context) {
        PurgeService.expireOldSimulations();
        PurgeService.startScheduledRunsIfDue();
    }
}
